class_name BlockEntry
extends RefCounted
## Shared block data acquisition for both the strategic map and in-field travel.
##
## A block is entered by arriving at it: there is no registration step, no
## ownership check and no admission gate. The only work here is fetching the
## authoritative geography the caller needs before a session can start. The
## same helpers serve the map UI and the M-key travel overlay so the retry,
## poll and download policy can never drift between the two paths.

const BASE := "http://127.0.0.1:8769"
const DOWNLOAD_ATTEMPTS := 3
const PREPARE_ATTEMPTS := 900
const POLL_SECONDS := 2.0

## Handles re-auth once and resends the exact same body, so a retried command is
## never duplicated. Callers own the token and device identity.
class Transport extends RefCounted:
	var parent: Node
	var token := ""
	var device := ""
	var auth_calls := 0
	## Optional transport override. Tests and harnesses substitute a stub here so
	## the retry, poll and download policy runs unchanged against fake responses.
	var poster: Callable
	var authenticator: Callable
	## Optional wait override; defaults to a real scene-tree timer.
	var waiter: Callable

	func _init(owner: Node) -> void:
		parent = owner

	func authenticate() -> bool:
		auth_calls += 1
		if authenticator.is_valid():
			token = str(authenticator.call())
			return not token.is_empty()
		var client = Nakama.create_client("defaultkey", "127.0.0.1", 7352, "http", 8, NakamaLogger.LOG_LEVEL.WARNING)
		var auth = await client.authenticate_device_async(device, null, true)
		if auth == null or not auth.valid:
			token = ""
			return false
		token = auth.token
		return true

	static func identity_rejected(result: Dictionary) -> bool:
		return result.get("error", "") == "identity_rejected" or int(result.get("http_status", 0)) == 401

	func post(url: String, body: Dictionary, timeout: float = 8.0) -> Dictionary:
		if poster.is_valid():
			return await poster.call(url, body, timeout)
		return await BlockHTTP.post(parent, url, token, body, timeout)

	func authenticated_post(url: String, body: Dictionary, timeout: float = 8.0) -> Dictionary:
		var result := await post(url, body, timeout)
		if not identity_rejected(result):
			return result
		if not await authenticate():
			return {"error": "identity_unavailable", "http_status": 503}
		# One retry only, with the exact same payload.
		return await post(url, body, timeout)

	func prepare(block_id: String, on_progress: Callable = Callable(), poll_seconds: float = POLL_SECONDS) -> Dictionary:
		var started := Time.get_ticks_msec()
		for _attempt in range(PREPARE_ATTEMPTS):
			var result := await authenticated_post(BASE + "/v1/worlds/prepare", {"block_id": block_id}, 10.0)
			if identity_rejected(result) or result.get("error") == "identity_unavailable":
				return {"error": "identity_unavailable", "http_status": 503}
			if result.get("state") == "ready":
				return {"state": "ready"}
			if result.get("state") == "failed":
				return {"error": result.get("error", "world_prepare_failed"), "state": "failed"}
			# A deferred acquisition is an upstream cooldown, not a permanent error.
			if result.has("error") and result.get("state") != "deferred" and not BlockHTTP.retryable(result):
				return result
			if on_progress.is_valid():
				on_progress.call(BlockEntry.preparation_message(result, int((Time.get_ticks_msec() - started) / 1000)))
			await _delay(poll_seconds, "prepare")
		return {"error": "world_prepare_timeout", "state": "timeout"}

	func download(block_id: String, on_progress: Callable = Callable(), path: String = "") -> Dictionary:
		# Read-only downloads may be retried, but never loop indefinitely and
		# never retry permanent failures (oversized data, rejection, bad JSON).
		var result: Dictionary = {}
		for attempt in range(DOWNLOAD_ATTEMPTS):
			if on_progress.is_valid():
				on_progress.call("正在下载区块数据（%d / %d）…" % [attempt + 1, DOWNLOAD_ATTEMPTS])
			result = await authenticated_post(BASE + "/v1/worlds/data", {"block_id": block_id}, 20.0)
			if not result.has("error") or not BlockHTTP.retryable(result):
				break
			if identity_rejected(result) or result.get("error") == "identity_unavailable":
				break
			if attempt + 1 < DOWNLOAD_ATTEMPTS:
				if on_progress.is_valid():
					on_progress.call("下载暂时失败：%s。正在重试（%d / %d）…" % [BlockHTTP.error_message(result), attempt + 2, DOWNLOAD_ATTEMPTS])
				await _delay(float(attempt + 1), "download")
		if result.has("error"):
			return result
		var payload_path := BlockEntry.world_path(block_id) if path.is_empty() else path
		var file := FileAccess.open(payload_path, FileAccess.WRITE)
		if file == null:
			return {"error": "world_store_failed"}
		file.store_string(JSON.stringify(result))
		file.close()
		var stored: Dictionary = result.duplicate()
		stored["payload_path"] = payload_path
		return stored

	func _delay(seconds: float, phase: String = "") -> void:
		if waiter.is_valid():
			# The phase lets the caller route each wait to its own hook, so a test
			# never has to guess which wait a given duration belongs to.
			await waiter.call(seconds, phase)
			return
		if parent == null or not parent.is_inside_tree():
			return
		await parent.get_tree().create_timer(seconds).timeout

## Prepare and download in one call — the whole "arrive at a block" prerequisite.
static func acquire(owner: Node, device: String, block_id: String, on_progress: Callable = Callable()) -> Dictionary:
	var transport := Transport.new(owner)
	transport.device = device
	if not await transport.authenticate():
		return {"error": "identity_unavailable", "http_status": 503}
	var ready := await transport.prepare(block_id, on_progress)
	if ready.get("state", "") != "ready":
		return ready
	return await transport.download(block_id, on_progress)

static func world_path(block_id: String) -> String:
	return "user://colony-world-%s.json" % block_id.replace("/", "-")

static func preparation_message(result: Dictionary, elapsed_seconds: int) -> String:
	if result.get("state") == "deferred":
		var remaining := maxi(0, int(ceil(float(result.get("retry_at", 0)) - Time.get_unix_time_from_system())))
		return "地理数据源暂时不可用，%d 秒后自动重试；已完成的数据保留（已等待 %ds）。\n%s" % [remaining, elapsed_seconds, str(result.get("error", ""))]
	if result.has("error"):
		return "区块服务暂时不可用，正在重试（%ds）：%s" % [elapsed_seconds, str(result.error)]
	var phases := {"terrain": "获取高程", "landcover": "获取地表覆盖", "osm": "获取地理要素", "normalizing": "整理区块数据", "water": "生成水体"}
	var detail := str(phases.get(str(result.get("phase", "")), "等待区块数据任务"))
	if result.has("total"):
		detail += " · %d / %d" % [result.get("completed", 0), result.total]
	return "%s（%ds）" % [detail, elapsed_seconds]
