extends SceneTree

const Quote = preload("res://game/systems/shelter/expedition_supply_quote_candidate.gd")
var checks := 0
var failures := 0

func _initialize() -> void:
	run.call_deferred()

func check(ok: bool, label: String) -> void:
	checks += 1
	print(("PASS " if ok else "FAIL ") + label)
	if not ok:
		failures += 1
		push_error(label)

func reject(result: Dictionary, code: String, label: String) -> void:
	check(result == {"ok": false, "code": code}, label)

func run() -> void:
	var c := {"action_id": "qa-1", "expedition_proposal_id": "proposal-1",
		"destination_id": "qa-target", "slot_key": "qa-slot", "save_id": "qa-save",
		"actor_id": "player", "ruleset_version": "qa-rules", "policy_version": "qa-only",
		"resident_ids": ["r2", "r1"], "minute": 10, "requested_departure_minute": 20, "valid_until_minute": 15,
		"revisions": {"inventory:player": 0, "inventory:storage": 0, "residents": 0, "world": 0}}
	# Synthetic amounts, not adopted economy.
	var p := {"version": "qa-only", "per_resident": {"crop.potato": 2, "material.salvage": 1},
		"source_containers": ["storage", "player"]}
	var items := [
		{"instance_id": "b", "type_id": "crop.potato", "container_id": "player", "quantity": 4},
		{"instance_id": "a", "type_id": "crop.potato", "container_id": "storage", "quantity": 5},
		{"instance_id": "c", "type_id": "material.salvage", "container_id": "storage", "quantity": 2},
		{"instance_id": "0", "type_id": "crop.potato", "container_id": "excluded", "quantity": 100}]
	var rows := [{"instance_id": "a", "resident_id": "r1", "quantity": 2},
		{"instance_id": "a", "resident_id": "r2", "quantity": 2},
		{"instance_id": "b", "resident_id": "r1", "quantity": 1}]
	var before := [c.duplicate(true), p.duplicate(true), items.duplicate(true), rows.duplicate(true)]
	var q := Quote.quote(c, p, items, rows)
	check(q.get("ok") == true, "valid quote")
	check(q.get("resident_ids") == ["r1", "r2"], "canonical group")
	check(q.get("item_requirements") == [{"type_id": "crop.potato", "quantity": 4}, {"type_id": "material.salvage", "quantity": 2}], "per-resident exact totals")
	check(q.get("selected_item_instances") == [
		{"instance_id": "a", "type_id": "crop.potato", "quantity": 1, "source_container": "storage"},
		{"instance_id": "b", "type_id": "crop.potato", "quantity": 3, "source_container": "player"},
		{"instance_id": "c", "type_id": "material.salvage", "quantity": 2, "source_container": "storage"}], "exact free instance allocation excluding other container")
	check(q.get("requires_atomic_dispatch_preflight") == true, "not dispatch receipt")
	check(q.get("reserved_food_excluded") == true, "reservations excluded")
	check([c, p, items, rows] == before, "no mutation")
	var reversed_items := items.duplicate(true)
	reversed_items.reverse()
	var reversed_rows := rows.duplicate(true)
	reversed_rows.reverse()
	var reversed_context := c.duplicate(true)
	reversed_context.resident_ids.reverse()
	check(q == Quote.quote(reversed_context, p, reversed_items, reversed_rows), "stable under input permutation")
	var short_rows := rows.duplicate(true)
	short_rows[2].quantity = 2
	reject(Quote.quote(c, p, items, short_rows), "INSUFFICIENT_RESOURCES", "reserved food cannot be spent")
	var bad_rows := rows.duplicate(true)
	bad_rows[0].quantity = 5
	reject(Quote.quote(c, p, items, bad_rows), "RESERVATION_OVERFLOW", "overbooked stack")
	bad_rows = rows.duplicate(true)
	bad_rows.append(rows[0].duplicate(true))
	reject(Quote.quote(c, p, items, bad_rows), "INVALID_RESERVATION", "duplicate resident instance row")
	bad_rows = rows.duplicate(true)
	bad_rows[0].instance_id = "missing"
	reject(Quote.quote(c, p, items, bad_rows), "INVALID_RESERVATION", "orphan reservation")
	var bad_items := items.duplicate(true)
	bad_items.append(items[0].duplicate(true))
	reject(Quote.quote(c, p, bad_items, rows), "INVALID_ITEM", "duplicate item instance")
	bad_items = items.duplicate(true)
	bad_items[2].quantity = 1
	reject(Quote.quote(c, p, bad_items, rows), "INSUFFICIENT_RESOURCES", "second requirement fails without partial allocation")
	for group in [[], ["r1"], ["r1", "r1"], ["r1", " r2"], ["r1", 2]]:
		var changed := c.duplicate(true)
		changed.resident_ids = group
		reject(Quote.quote(changed, p, items, rows), "INVALID_GROUP", "invalid group")
	reject(Quote.quote(c, {}, items, rows), "NEEDS_SUPPLY_POLICY", "missing policy")
	var wrong := p.duplicate(true)
	wrong.version = "old"
	reject(Quote.quote(c, wrong, items, rows), "NEEDS_SUPPLY_POLICY", "wrong version")
	for value in [0, -1, 1.5, true, 2147483647]:
		var invalid := p.duplicate(true)
		invalid.per_resident["crop.potato"] = value
		reject(Quote.quote(c, invalid, items, rows), "INVALID_POLICY", "invalid or overflowing rate")
	var time := c.duplicate(true)
	time.minute = 16
	reject(Quote.quote(time, p, items, rows), "INVALID_TIME", "expired quote window")
	time = c.duplicate(true)
	time.valid_until_minute = 21
	reject(Quote.quote(time, p, items, rows), "INVALID_TIME", "expiry beyond departure")
	var revision := c.duplicate(true)
	revision.revisions.erase("residents")
	reject(Quote.quote(revision, p, items, rows), "INVALID_CONTEXT", "missing resident revision")
	var empty_source := p.duplicate(true)
	empty_source.source_containers = []
	reject(Quote.quote(c, empty_source, items, rows), "NEEDS_SUPPLY_POLICY", "missing allowed sources")
	var no_storage := p.duplicate(true)
	no_storage.source_containers = ["player"]
	reject(Quote.quote(c, no_storage, items, rows), "INSUFFICIENT_RESOURCES", "excluded container unavailable")
	c.revisions.world = 1
	check(q.get("inventory_revisions_snapshot", {}).get("world") == 0, "quote evidence deep copied")

	c.revisions.world = 0
	var live := c.duplicate(true)
	var accepted := {"ok": true, "code": "SUPPLY_QUOTE_CURRENT", "requires_atomic_dispatch_preflight": true}
	check(Quote.revalidate(q, live, p, items, rows) == accepted, "fresh quote remains advisory")
	live.minute = 15
	check(Quote.revalidate(q, live, p, items, rows) == accepted, "inclusive deadline")
	live.minute = 16
	reject(Quote.revalidate(q, live, p, items, rows), "INVALID_TIME", "expired prior cannot proceed")
	live.minute = 9
	reject(Quote.revalidate(q, live, p, items, rows), "STALE_SUPPLY_QUOTE", "clock rollback")
	live.minute = 11
	live.revisions.world = 1
	reject(Quote.revalidate(q, live, p, items, rows), "STALE_SUPPLY_QUOTE", "changed trusted revision")
	live.revisions.world = 0
	for key in ["action_id", "expedition_proposal_id", "destination_id", "slot_key", "save_id", "actor_id", "ruleset_version"]:
		var changed := live.duplicate(true)
		changed[key] = "other"
		reject(Quote.revalidate(q, changed, p, items, rows), "STALE_SUPPLY_QUOTE", "changed identity " + key)
	var changed_group := live.duplicate(true)
	changed_group.resident_ids = ["r1", "r3"]
	reject(Quote.revalidate(q, changed_group, p, items, rows), "STALE_SUPPLY_QUOTE", "changed residents")
	var changed_deadline := live.duplicate(true)
	changed_deadline.valid_until_minute = 16
	reject(Quote.revalidate(q, changed_deadline, p, items, rows), "STALE_SUPPLY_QUOTE", "deadline cannot be extended")
	var changed_policy := p.duplicate(true)
	changed_policy.per_resident["crop.potato"] = 1
	reject(Quote.revalidate(q, live, changed_policy, items, rows), "STALE_SUPPLY_QUOTE", "changed policy amounts")
	var changed_rows := rows.duplicate(true)
	changed_rows[0].quantity = 1
	reject(Quote.revalidate(q, live, p, items, changed_rows), "STALE_SUPPLY_QUOTE", "changed exact allocation despite unchanged revision")
	reject(Quote.revalidate(q, live, p, items, short_rows), "INSUFFICIENT_RESOURCES", "new reservation prevents reuse")
	var tampered := q.duplicate(true)
	tampered.selected_item_instances[0].quantity = 2
	reject(Quote.revalidate(tampered, live, p, items, rows), "STALE_SUPPLY_QUOTE", "altered allocation")
	reject(Quote.revalidate({}, live, p, items, rows), "INVALID_PRIOR_QUOTE", "missing prior")
	var live_permuted := live.duplicate(true)
	live_permuted.resident_ids.reverse()
	var prior_snapshot := q.duplicate(true)
	var live_snapshot := live_permuted.duplicate(true)
	check(Quote.revalidate(q, live_permuted, p, reversed_items, reversed_rows) == accepted, "canonical revalidation")
	check(q == prior_snapshot and live_permuted == live_snapshot and [c, p, items, rows] == before, "revalidation is nonmutating")
	for key in ["save_id", "actor_id", "ruleset_version"]:
		var missing := live.duplicate(true)
		missing.erase(key)
		reject(Quote.quote(missing, p, items, rows), "INVALID_CONTEXT", "missing trusted identity " + key)
	var expanded_policy := p.duplicate(true)
	expanded_policy.source_containers.append("empty")
	reject(Quote.quote(live, expanded_policy, items, rows), "INVALID_CONTEXT", "eligible source needs inventory revision")
	var expanded_context := live.duplicate(true)
	expanded_context.revisions["inventory:empty"] = 0
	var baseline_expanded := Quote.quote(expanded_context, p, items, rows)
	reject(Quote.revalidate(baseline_expanded, expanded_context, expanded_policy, items, rows), "STALE_SUPPLY_QUOTE", "source policy changed even with same allocation and revisions")
	var reversed_policy := p.duplicate(true)
	reversed_policy.source_containers.reverse()
	check(Quote.revalidate(q, live, reversed_policy, items, rows) == accepted, "source policy set is canonical")
	var old_quote := q.duplicate(true)
	old_quote.quote_version = 1
	reject(Quote.revalidate(old_quote, live, p, items, rows), "INVALID_PRIOR_QUOTE", "legacy candidate quote cannot be silently reused")
	joint_cases(c, p, items, rows)
	print("A3 EXPEDITION SUPPLY TESTS: %d checks, %d failures" % [checks, failures])
	quit(0 if failures == 0 else 1)

func joint_cases(c: Dictionary, p: Dictionary, items: Array, rows: Array) -> void:
	var first := c.duplicate(true)
	var second := c.duplicate(true)
	second.action_id = "qa-2"
	second.expedition_proposal_id = "proposal-2"
	second.resident_ids = ["r3", "r4"]
	var q1 := Quote.quote(first, p, items, rows)
	var q2 := Quote.quote(second, p, items, rows)
	check(q1.ok and q2.ok, "individually valid competing quotes")
	var e1 := {"prior": q1, "context": first, "policy": p}
	var e2 := {"prior": q2, "context": second, "policy": p}
	reject(Quote.joint_preflight([e1, e2], items, rows), "SUPPLY_CONFLICT", "individually valid quotes overbook shared instance")
	reject(Quote.joint_preflight([e2, e1], items, rows), "SUPPLY_CONFLICT", "conflict survives reverse ordering")
	reject(Quote.joint_preflight([e1, e1], items, rows), "DUPLICATE_REQUEST", "same request cannot appear twice")
	var overlap := second.duplicate(true)
	overlap.resident_ids = ["r2", "r3"]
	var overlap_entry := {"prior": Quote.quote(overlap, p, items, rows), "context": overlap, "policy": p}
	reject(Quote.joint_preflight([e1, overlap_entry], items, rows), "PARTICIPANT_CONFLICT", "one resident cannot join two proposals")
	var mixed := second.duplicate(true)
	mixed.save_id = "different-save"
	var mixed_entry := {"prior": Quote.quote(mixed, p, items, rows), "context": mixed, "policy": p}
	reject(Quote.joint_preflight([e1, mixed_entry], items, rows), "MIXED_SNAPSHOT", "mixed save identity")
	mixed = second.duplicate(true)
	mixed.revisions.world += 1
	mixed_entry = {"prior": Quote.quote(mixed, p, items, rows), "context": mixed, "policy": p}
	reject(Quote.joint_preflight([e1, mixed_entry], items, rows), "MIXED_SNAPSHOT", "mixed revision snapshot")
	var duplicate_proposal := second.duplicate(true)
	duplicate_proposal.expedition_proposal_id = first.expedition_proposal_id
	var duplicate_entry := {"prior": Quote.quote(duplicate_proposal, p, items, rows), "context": duplicate_proposal, "policy": p}
	reject(Quote.joint_preflight([e1, duplicate_entry], items, rows), "DUPLICATE_REQUEST", "proposal ID cannot be repeated")
	var stock := [{"instance_id": "shared", "type_id": "crop.potato", "container_id": "player", "quantity": 5}]
	var reserved := [{"instance_id": "shared", "resident_id": "r5", "quantity": 1}]
	var small_policy := {"version": p.version, "per_resident": {"crop.potato": 1}, "source_containers": ["player"]}
	var small1 := {"prior": Quote.quote(first, small_policy, stock, reserved), "context": first, "policy": small_policy}
	var small2 := {"prior": Quote.quote(second, small_policy, stock, reserved), "context": second, "policy": small_policy}
	var before := [small1.duplicate(true), small2.duplicate(true), stock.duplicate(true), reserved.duplicate(true)]
	var joint := Quote.joint_preflight([small1, small2], stock, reserved)
	check(joint == {"ok": true, "code": "JOINT_SUPPLY_CURRENT", "allocated_totals": [{"instance_id": "shared", "quantity": 4}], "requires_atomic_dispatch_preflight": true}, "exact free boundary permits shared stack")
	check(joint == Quote.joint_preflight([small2, small1], stock, reserved), "successful totals independent of order")
	check([small1, small2, stock, reserved] == before, "joint preflight nonmutating")
	var short_stock := stock.duplicate(true)
	short_stock[0].quantity = 4
	reject(Quote.joint_preflight([small1, small2], short_stock, reserved), "SUPPLY_CONFLICT", "one unit short despite both quotes current")
	var changed := small2.duplicate(true)
	changed.context.revisions["inventory:player"] += 1
	reject(Quote.joint_preflight([small1, changed], stock, reserved), "STALE_SUPPLY_QUOTE", "stale member rejects whole batch")
	reject(Quote.joint_preflight([], stock, reserved), "INVALID_BATCH", "empty batch")
	reject(Quote.joint_preflight([small1, {}], stock, reserved), "INVALID_BATCH", "malformed member")
	var invalid_rows := reserved.duplicate(true)
	invalid_rows[0].quantity = 6
	reject(Quote.joint_preflight([small1, small2], stock, invalid_rows), "RESERVATION_OVERFLOW", "invalid authoritative reservation rejects batch")
