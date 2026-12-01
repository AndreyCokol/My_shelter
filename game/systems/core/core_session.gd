extends RefCounted

signal committed(result: Dictionary)
signal state_loaded

const JsonNumbers = preload("res://game/state/json_numbers.gd")
const EventBus = preload("res://game/systems/core/event_bus.gd")
const Receipts = preload("res://game/systems/core/action_receipt.gd")
const PauseRegistry = preload("res://game/systems/core/pause_registry.gd")
var pauses = PauseRegistry.new()
var events = EventBus.new()
var _load_serial: int = 0
var _legacy_receipts_present: bool = false
var _state: Dictionary = initial_state()
var _busy: bool = false
var _recovery_token: int = 0
var _domain_owner: RefCounted # Retain planner/normalizer lifetime without a session cycle.
var _state_validator: Callable = validate
var _normalizer: Callable = _normalize_core
var _planner: Callable = _plan_core
var runtime_required: bool = false
var runtime_preparer: Callable # Trusted staged runtime adapter; never serialized.

func _init(start: Dictionary = {}, validator: Callable = Callable(), normalizer: Callable = Callable(), planner: Callable = Callable()) -> void:
	if not start.is_empty():
		_state = start.duplicate(true)
	if validator.is_valid():
		_state_validator = validator
	if normalizer.is_valid():
		_normalizer = normalizer
	if planner.is_valid():
		_planner = planner
	_state = JsonNumbers.normalize_numbers(_state)
	_legacy_receipts_present = Receipts.has_legacy(_state.get("completed_actions", {}))

static func _normalize_core(request: Dictionary) -> Dictionary:
	var payload = request.get("payload", {})
	if request.get("command_type") != "core.increment" or not payload is Dictionary or not valid_integer(payload.get("amount")) or payload.amount <= 0:
		return {"ok": false}
	return {"ok": true, "payload": {"amount": int(payload.amount)}}

static func _plan_core(tentative: Dictionary, request: Dictionary) -> Dictionary:
	tentative.counter += int(request.payload.amount)
	return {"ok": true, "data": {"counter": tentative.counter}}


static func initial_state() -> Dictionary:
	return {"schema_version": 1, "scope": "core-bootstrap", "state_revision": 0, "counter": 0, "completed_actions": {}}

func get_snapshot(include_receipts: bool = true) -> Dictionary:
	if include_receipts:
		return _state.duplicate(true)
	# A hot-path read for combat/HUD: copy the live state only AFTER excluding
	# the unbounded durable receipt ledger. Never expose mutable live references.
	var view: Dictionary = _state.duplicate()
	view.erase("completed_actions")
	return view.duplicate(true)

static func valid_integer(value) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floor(float(value)) and value >= 0 and value <= 9007199254740991

static func validate(state: Dictionary) -> bool:
	if state.get("schema_version") != 1 or state.get("scope") != "core-bootstrap":
		return false
	if not valid_integer(state.get("counter")) or not valid_integer(state.get("state_revision")) or not state.get("completed_actions") is Dictionary:
		return false
	for action_id in state.completed_actions:
		if not Receipts.valid(action_id, state.completed_actions[action_id], state.state_revision):
			return false
	return true

# Mount an already-authoritative snapshot without writing a checkpoint or
# publishing domain events. Initial mount and remount share the same trusted
# runtime veto and busy barrier as transactional load/execute.
func mount_current_runtime() -> bool:
	if _busy or _recovery_token != 0:
		return false
	_busy = true
	var ticket := _prepare_runtime(_state, "load")
	if not ticket.get("ok", false):
		_busy = false
		return false
	if not _valid_runtime_callbacks(ticket) or not ticket.has("install") or not _runtime_precommit_ok(ticket):
		_discard_runtime(ticket)
		_busy = false
		return false
	# Installation can affect scene ownership; if it fails, require explicit
	# recovery instead of letting commands operate on a partially mounted world.
	if not _install_runtime(ticket):
		_ensure_recovery()
		_busy = false
		return false
	_busy = false
	return true

func load_checkpoint(store, use_backup: bool = false) -> Dictionary:
	if _busy:
		return _result(false, "UNAVAILABLE", "")
	_busy = true
	var token: int = pauses.acquire_pause("load")
	var loaded: Dictionary = store.read_checkpoint(store.path + ".bak" if use_backup else "")
	if not loaded.ok or not _state_validator.call(loaded.get("state", {})):
		pauses.release_pause(token)
		_busy = false
		return _result(false, "INVALID_STATE", "")
	var ticket := _prepare_runtime(loaded.state, "load")
	if not ticket.get("ok", false):
		pauses.release_pause(token)
		_busy = false
		return _result(false, "UNAVAILABLE", "")
	if not _valid_runtime_callbacks(ticket) or not _runtime_precommit_ok(ticket):
		_discard_runtime(ticket)
		pauses.release_pause(token)
		_busy = false
		return _result(false, "UNAVAILABLE", "")
	# Explicit recovery preserves damaged primary and restores selected backup.
	if use_backup and not store.restore_checkpoint(loaded.state):
		_discard_runtime(ticket)
		pauses.release_pause(token)
		_busy = false
		return _result(false, "SAVE_FAILED", "")
	# One root swap after all validation. Domain validators join here in G1b.
	_state = loaded.state.duplicate(true)
	_legacy_receipts_present = Receipts.has_legacy(_state.completed_actions)
	if not _install_runtime(ticket):
		_ensure_recovery()
		pauses.release_pause(token)
		_busy = false
		return _result(false, "UNAVAILABLE", "")
	if _recovery_token != 0:
		pauses.release_pause(_recovery_token)
		_recovery_token = 0
	pauses.release_pause(token)
	events.reset_history()
	_load_serial += 1
	_publish_events([{"event_type": "state_loaded", "payload": {"schema_version": _state.schema_version, "state_revision": _state.state_revision}}], "load:%d" % _load_serial)
	state_loaded.emit()
	_busy = false
	return _result(true, "OK", "")

# Shared transactional executor; its default planner is only a bootstrap fixture.
func execute(request: Dictionary, store) -> Dictionary:
	var action_id = request.get("action_id", "")
	var payload = request.get("payload", {})
	if not action_id is String or action_id.is_empty() or not payload is Dictionary:
		return _result(false, "INVALID_ARGUMENT", "")
	var normalized: Dictionary = _normalizer.call(request)
	if not normalized.get("ok", false):
		return _result(false, "INVALID_ARGUMENT", action_id)
	var context = request.get("context", {})
	if not context is Dictionary:
		return _result(false, "INVALID_ARGUMENT", action_id)
	var actor = context.get("actor_id", "")
	if not actor is String or actor.is_empty():
		return _result(false, "INVALID_ARGUMENT", action_id)
	# Only meaningful fields of this typed command participate; JSON key order,
	# scene and optimistic revisions are transport context.
	var fingerprint := JSON.stringify([request.command_type, actor, normalized.payload]).sha256_text()
	if _recovery_token != 0 or _busy:
		return _result(false, "UNAVAILABLE", action_id)
	if _state.completed_actions.has(action_id):
		var receipt = _state.completed_actions[action_id]
		if Receipts.fingerprint(receipt) != fingerprint:
			return _result(false, "ACTION_CONFLICT", action_id)
		return Receipts.replay(action_id, receipt)
	if pauses.is_paused() and request.command_type != "session.save":
		return _result(false, "PAUSED", action_id)
	_busy = true
	var tentative := _state.duplicate(true)
	var typed_request := request.duplicate(true)
	typed_request.payload = normalized.payload
	var planned: Dictionary = _planner.call(tentative, typed_request)
	if not planned.get("ok", false):
		_busy = false
		var failed := _result(false, planned.get("code", "INVALID_STATE"), action_id)
		failed.data = planned.get("data", {}).duplicate(true)
		return failed
	tentative = JsonNumbers.normalize_numbers(tentative)
	tentative.state_revision += 1
	var result := _result(true, "OK", action_id)
	result.state_revision = tentative.state_revision
	result.data = planned.get("data", {}).duplicate(true)
	if _legacy_receipts_present:
		Receipts.compact_canonical_legacy(tentative.completed_actions, tentative.state_revision)
	tentative.completed_actions[action_id] = Receipts.pack(fingerprint, result)
	if not _state_validator.call(tentative):
		_busy = false
		return _result(false, "INVALID_STATE", action_id)
	var drafts = planned.get("events", [])
	if not _valid_drafts(drafts, tentative.get("game_time_minutes", 0)):
		_busy = false
		return _result(false, "INVALID_STATE", action_id)
	var ticket := _prepare_runtime(tentative, "command")
	if not ticket.get("ok", false):
		_busy = false
		return _result(false, "UNAVAILABLE", action_id)
	# The trusted runtime adapter may veto just before the durable write.
	# This hook is synchronous: no await, mutation, or player-supplied callable.
	if not _valid_runtime_callbacks(ticket) or not _runtime_precommit_ok(ticket):
		_discard_runtime(ticket)
		_busy = false
		return _result(false, "UNAVAILABLE", action_id)
	var written: Dictionary = store.write_checkpoint(tentative, _state_validator)
	if not written.get("committed", false):
		_discard_runtime(ticket)
		_busy = false
		return _result(false, "SAVE_FAILED", action_id)
	if written.get("recover", false):
		_discard_runtime(ticket)
		_ensure_recovery()
		_busy = false
		return _result(false, "UNAVAILABLE", action_id)
	_state = tentative
	_legacy_receipts_present = Receipts.has_legacy(_state.completed_actions)
	if not _install_runtime(ticket):
		_ensure_recovery()
		_busy = false
		return _result(false, "UNAVAILABLE", action_id)
	_publish_events(drafts, action_id)
	committed.emit(result.duplicate(true))
	_busy = false
	return result

func _result(ok: bool, code: String, action_id: String) -> Dictionary:
	return {"ok": ok, "code": code, "action_id": action_id, "state_revision": _state.state_revision, "data": {}, "message_key": "core." + code.to_lower()}

# Fast path for sub-minute physics frames. Only the bounded fractional
# remainder changes, so avoid duplicating and globally validating a potentially
# large CampaignState 60 times/second. Full calendar ticks still go through
# apply_runtime's transactional validation barrier and increment revision.
# The remainder remains part of the authoritative save snapshot on any commit.
func try_accumulate_fractional_clock(delta: float, rate: float) -> bool:
	if _busy or _recovery_token != 0 or pauses.is_paused() or _state.get("scope") != "campaign-core":
		return false
	if not is_finite(delta) or delta < 0 or not is_finite(rate) or rate <= 0:
		return false
	var old = _state.get("clock_remainder")
	if not (old is float or old is int) or not is_finite(float(old)) or old < 0 or old >= 1:
		return false
	var accumulated: float = float(old) + delta * rate
	if not is_finite(accumulated) or accumulated < 0 or accumulated + 0.000000001 >= 1.0:
		return false
	_state.clock_remainder = accumulated
	return true

# Trusted runtime hook for the calendar; never exposed as a player payload.
# It uses the same serialization/validation barrier but does not write each frame.
func apply_runtime(plan: Callable, event_factory: Callable = Callable()) -> bool:
	if _busy or _recovery_token != 0 or pauses.is_paused():
		return false
	_busy = true
	var tentative := _state.duplicate(true)
	if not plan.call(tentative):
		_busy = false
		return false
	tentative = JsonNumbers.normalize_numbers(tentative)
	tentative.state_revision += 1
	var drafts: Array = event_factory.call(_state.duplicate(true), tentative.duplicate(true)) if event_factory.is_valid() else []
	if not _valid_drafts(drafts, tentative.get("game_time_minutes", 0)) or not _state_validator.call(tentative):
		_busy = false
		return false
	_state = tentative
	_publish_events(drafts, "runtime:%d" % _state.state_revision)
	_busy = false
	return true

func _prepare_runtime(candidate: Dictionary, reason: String) -> Dictionary:
	if runtime_preparer.is_valid():
		return runtime_preparer.call(candidate.duplicate(true), reason)
	if runtime_required:
		return {"ok": false}
	return {"ok": true}

# Existing runtime tickets without a veto remain compatible. A present but
# invalid callable or non-boolean answer is a rejection, not implicit success.
static func _runtime_precommit_ok(ticket: Dictionary) -> bool:
	if not ticket.has("precommit_check"):
		return true
	var guard = ticket["precommit_check"]
	if not guard is Callable or not guard.is_valid():
		return false
	# Contract: zero unbound arguments; never invoke a wrong-signature guard.
	if guard.get_argument_count() != 0:
		return false
	var decision = guard.call()
	return decision is bool and decision == true

# Malformed trusted lifecycle callbacks must not reach the durable boundary.
# No-op tickets may omit install/discard; explicitly present callbacks must
# be callable with zero unbound arguments.
static func _valid_runtime_callbacks(ticket: Dictionary) -> bool:
	for key in ["install", "discard"]:
		if ticket.has(key):
			var callback = ticket[key]
			if not callback is Callable or not callback.is_valid() or callback.get_argument_count() != 0:
				return false
	return true

static func _discard_runtime(ticket: Dictionary) -> void:
	var discard = ticket.get("discard", Callable())
	if discard is Callable and discard.is_valid() and discard.get_argument_count() == 0:
		discard.call()

static func _install_runtime(ticket: Dictionary) -> bool:
	if not ticket.has("install"):
		return true
	var install = ticket["install"]
	if not install is Callable or not install.is_valid() or install.get_argument_count() != 0:
		return false
	var decision = install.call()
	return decision is bool and decision == true

func _ensure_recovery() -> void:
	if _recovery_token == 0:
		_recovery_token = pauses.acquire_pause("recovery")

func is_busy() -> bool:
	return _busy

func requires_recovery() -> bool:
	return _recovery_token != 0

static func _valid_drafts(drafts, max_minute: int = 0) -> bool:
	if not drafts is Array:
		return false
	for draft in drafts:
		if not draft is Dictionary or not (draft.get("event_type") is String or draft.get("event_type") is StringName) or str(draft.event_type).is_empty() or not draft.get("payload") is Dictionary:
			return false
		if draft.has("game_minute") and (not valid_integer(draft.game_minute) or draft.game_minute > max_minute):
			return false
	return true

func _publish_events(drafts: Array, action_id: String) -> void:
	for i in range(drafts.size()):
		var draft: Dictionary = drafts[i]
		events.publish_after_commit({
			"event_id": "%s:%s:%d" % [_state.get("save_id", _state.scope), action_id.sha256_text(), i],
			"event_type": str(draft.event_type), "action_id": action_id,
			"game_minute": draft.get("game_minute", _state.get("game_time_minutes", 0)),
			"state_revision": _state.state_revision, "payload": JsonNumbers.normalize_numbers(draft.payload)})
