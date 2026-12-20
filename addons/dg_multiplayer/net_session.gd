extends Node
## Reusable multiplayer session autoload supporting Steam (GodotSteam + SteamMultiplayerPeer)
## and Local/LAN (ENetMultiplayerPeer) backends.
##
## Architecture ported from DeliverGames Unity `com.delivergames.multiplayer`:
## - Warm up Steam Datagram Relay at startup (`initRelayNetworkAccess`)
## - Manual `steamInitEx` + per-frame `run_callbacks()` (avoids GodotSteam auto-init warning)
## - Protocol version check during Hello handshake and Steam lobby metadata
## - Generous 30 s join timeout for cold Steam relay routes
## - Lobby-gated Steam P2P + `+connect_lobby` launch arg & invite support

enum BackendMode {
	NONE,
	STEAM,
	LOCAL,
}

const LOBBY_KEY_GAME := "dg.game"
const LOBBY_KEY_PROTOCOL := "dg.protocol"
const LOBBY_KEY_HOST := "dg.host"
const LOBBY_KEY_NAME := "dg.name"

const LOBBY_TYPE_FRIENDS_ONLY := 1
const LOBBY_TYPE_PUBLIC := 2
const LOBBY_ENTER_SUCCESS := 1
const FRIEND_FLAG_IMMEDIATE := 0x04

signal session_changed()
signal player_joined(peer_id: int, info: Dictionary)
signal player_left(peer_id: int)
signal status_changed(text: String)
signal lobbies_updated(lobbies: Array)
signal session_closed(reason: String)

var config: DGNetConfig = DGNetConfig.new()

var _steam: Object = null
var steam_available: bool = false
var steam_error: String = ""
var local_steam_id: int = 0
var local_steam_name: String = ""

var backend_mode: BackendMode = BackendMode.NONE
var is_online: bool = false
var is_host: bool = false
var is_connecting: bool = false
var current_lobby_id: int = 0
var status_text: String = "Offline"
var local_player_name: String = "Player"

## Maps peer_id (int) -> { "id": int, "name": String, "steam_id": int, "slot": int }
var players: Dictionary = {}

var _join_deadline_msec: int = 0
var _pending_steam_lobby_join: bool = false
var _pending_lobbies: Array = []


func _ready() -> void:
	_connect_multiplayer_signals()
	_init_steam()
	local_player_name = local_steam_name if steam_available and not local_steam_name.is_empty() else "Player_%d" % (randi() % 900 + 100)
	_check_launch_lobby_arg()


func _process(_delta: float) -> void:
	if steam_available and _steam != null:
		_steam.run_callbacks()

	if is_connecting and _join_deadline_msec > 0 and Time.get_ticks_msec() >= _join_deadline_msec:
		leave("Connection timed out.")


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		leave("")


func _exit_tree() -> void:
	leave("")
	if steam_available and _steam != null and _steam.has_method("steamShutdown"):
		_steam.steamShutdown()


func _connect_multiplayer_signals() -> void:
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)


func _init_steam() -> void:
	if not Engine.has_singleton("Steam"):
		steam_error = "GodotSteam singleton not loaded."
		_set_status("Offline (Steam GDExtension not loaded)")
		return

	_steam = Engine.get_singleton("Steam")
	if not _steam.has_method("steamInitEx"):
		steam_error = "Steam singleton missing steamInitEx."
		_set_status("Offline (Steam API mismatch)")
		return

	var result: Dictionary = _steam.steamInitEx(config.app_id, false)
	var status_code: int = int(result.get("status", -1))
	if status_code != 0:
		steam_error = str(result.get("verbal", "Unknown Steam init error"))
		_set_status("Steam unavailable: %s" % steam_error)
		return

	steam_available = true
	local_steam_id = int(_steam.getSteamID())
	local_steam_name = _clean_name(str(_steam.getPersonaName()))
	# Warm up Steam Datagram Relay immediately (DeliverGames lesson).
	if _steam.has_method("initRelayNetworkAccess"):
		_steam.initRelayNetworkAccess()

	_steam.lobby_created.connect(_on_steam_lobby_created)
	_steam.lobby_joined.connect(_on_steam_lobby_joined)
	_steam.lobby_chat_update.connect(_on_steam_lobby_chat_update)
	_steam.lobby_match_list.connect(_on_steam_lobby_match_list)
	_steam.join_requested.connect(_on_steam_join_requested)

	_set_status("Steam ready (%s, App %d)" % [local_steam_name, config.app_id])


func _check_launch_lobby_arg() -> void:
	if not steam_available:
		return
	var args: PackedStringArray = OS.get_cmdline_args()
	for i in range(args.size() - 1):
		if args[i] == "+connect_lobby":
			var lobby_id: int = args[i + 1].to_int()
			if lobby_id > 0:
				call_deferred("join_steam_lobby", lobby_id, local_player_name)
			break


func get_steam() -> Object:
	return _steam if steam_available else null


func get_local_peer_id() -> int:
	if not is_online:
		return 1
	return multiplayer.get_unique_id()


func get_mode_label() -> String:
	match backend_mode:
		BackendMode.STEAM:
			return "Steam"
		BackendMode.LOCAL:
			return "Local (ENet)"
		_:
			return "Offline"


# ------------------------------------------------------------------ Steam backend

func host_steam(player_name: String = "", public_lobby: bool = true) -> bool:
	if not steam_available:
		_set_status("Steam unavailable: %s" % steam_error)
		return false
	if not ClassDB.class_exists("SteamMultiplayerPeer"):
		_set_status("SteamMultiplayerPeer class not available.")
		return false

	leave("")
	local_player_name = _clean_name(player_name if not player_name.is_empty() else local_player_name)
	backend_mode = BackendMode.STEAM
	is_connecting = true
	_join_deadline_msec = Time.get_ticks_msec() + int(config.join_timeout_sec * 1000.0)
	_set_status("Creating Steam lobby...")
	session_changed.emit()

	var lobby_type: int = LOBBY_TYPE_PUBLIC if public_lobby else LOBBY_TYPE_FRIENDS_ONLY
	_steam.createLobby(lobby_type, config.max_players)
	return true


func join_steam_lobby(lobby_id: int, player_name: String = "") -> bool:
	if not steam_available:
		_set_status("Steam unavailable: %s" % steam_error)
		return false
	if lobby_id <= 0:
		_set_status("Invalid Steam lobby ID.")
		return false
	if not ClassDB.class_exists("SteamMultiplayerPeer"):
		_set_status("SteamMultiplayerPeer class not available.")
		return false
	if current_lobby_id == lobby_id and (is_online or is_connecting):
		return true

	leave("")
	local_player_name = _clean_name(player_name if not player_name.is_empty() else local_player_name)
	backend_mode = BackendMode.STEAM
	is_connecting = true
	_pending_steam_lobby_join = true
	_join_deadline_msec = Time.get_ticks_msec() + int(config.join_timeout_sec * 1000.0)
	_set_status("Joining Steam lobby %d..." % lobby_id)
	session_changed.emit()

	_steam.joinLobby(lobby_id)
	return true


func invite_steam_friends() -> void:
	if not steam_available or current_lobby_id <= 0:
		_set_status("Create a Steam lobby before inviting friends.")
		return
	if _steam.isOverlayEnabled():
		_steam.activateGameOverlayInviteDialog(current_lobby_id)
	else:
		_set_status("Steam overlay is disabled. Share Lobby ID: %d" % current_lobby_id)


func request_lobbies() -> void:
	if not steam_available:
		lobbies_updated.emit([])
		return

	_pending_lobbies.clear()
	var seen: Dictionary = {}

	# Friends currently in a lobby for this app.
	var friend_count: int = int(_steam.getFriendCount(FRIEND_FLAG_IMMEDIATE))
	for i in range(friend_count):
		var friend_id: int = int(_steam.getFriendByIndex(i, FRIEND_FLAG_IMMEDIATE))
		var game_info: Dictionary = _steam.getFriendGamePlayed(friend_id)
		if game_info.is_empty():
			continue
		var game_id: int = int(game_info.get("id", 0))
		var friend_lobby_id: int = int(game_info.get("lobby", 0))
		if game_id == config.app_id and friend_lobby_id > 0 and not seen.has(friend_lobby_id):
			seen[friend_lobby_id] = true
			var friend_name: String = str(_steam.getFriendPersonaName(friend_id))
			_pending_lobbies.append({
				"lobby_id": friend_lobby_id,
				"name": "%s (Friend)" % friend_name,
				"members": int(_steam.getNumLobbyMembers(friend_lobby_id)),
				"source": "friend",
			})

	# Also query public lobbies tagged with our game tag.
	_steam.addRequestLobbyListStringFilter(LOBBY_KEY_GAME, config.game_tag, 0)
	_steam.requestLobbyList()
	lobbies_updated.emit(_pending_lobbies.duplicate())


func _on_steam_lobby_created(connect_result: int, lobby_id: int) -> void:
	if backend_mode != BackendMode.STEAM or not is_connecting:
		if connect_result == 1 and lobby_id > 0:
			_steam.leaveLobby(lobby_id)
		return

	if connect_result != 1:
		leave("Failed to create Steam lobby (code %d)." % connect_result)
		return

	current_lobby_id = lobby_id
	_steam.setLobbyData(lobby_id, LOBBY_KEY_GAME, config.game_tag)
	_steam.setLobbyData(lobby_id, LOBBY_KEY_PROTOCOL, str(config.protocol_version))
	_steam.setLobbyData(lobby_id, LOBBY_KEY_HOST, str(local_steam_id))
	_steam.setLobbyData(lobby_id, LOBBY_KEY_NAME, local_player_name)

	var peer: MultiplayerPeer = ClassDB.instantiate("SteamMultiplayerPeer")
	if peer == null:
		leave("Could not instantiate SteamMultiplayerPeer.")
		return

	var err: Error = peer.host_with_lobby(lobby_id)
	if err != OK:
		leave("SteamMultiplayerPeer.host_with_lobby failed (err %d)." % err)
		return

	multiplayer.multiplayer_peer = peer
	is_connecting = false
	_join_deadline_msec = 0
	is_online = true
	is_host = true
	_register_player(1, local_player_name, local_steam_id)
	_set_status("Hosting Steam Lobby %d" % lobby_id)
	session_changed.emit()


func _on_steam_lobby_joined(lobby_id: int, _permissions: int, _locked: bool, response: int) -> void:
	if is_host:
		return
	if not _pending_steam_lobby_join or backend_mode != BackendMode.STEAM:
		if lobby_id > 0:
			_steam.leaveLobby(lobby_id)
		return

	_pending_steam_lobby_join = false
	current_lobby_id = lobby_id

	if response != LOBBY_ENTER_SUCCESS:
		leave("Could not enter Steam lobby (response %d)." % response)
		return

	var lobby_proto: String = str(_steam.getLobbyData(lobby_id, LOBBY_KEY_PROTOCOL))
	if not lobby_proto.is_empty() and lobby_proto != str(config.protocol_version):
		leave("Protocol mismatch (lobby v%s vs local v%d)." % [lobby_proto, config.protocol_version])
		return

	var peer: MultiplayerPeer = ClassDB.instantiate("SteamMultiplayerPeer")
	if peer == null:
		leave("Could not instantiate SteamMultiplayerPeer.")
		return

	var err: Error = peer.connect_to_lobby(lobby_id)
	if err != OK:
		leave("SteamMultiplayerPeer.connect_to_lobby failed (err %d)." % err)
		return

	multiplayer.multiplayer_peer = peer
	_set_status("Connecting to host in lobby %d..." % lobby_id)
	session_changed.emit()


func _on_steam_lobby_chat_update(lobby_id: int, changed_id: int, _making_change_id: int, chat_state: int) -> void:
	if not steam_available or current_lobby_id <= 0 or lobby_id != current_lobby_id:
		return
	# Detect host leaving (bits 0x02 left, 0x04 disconnected, 0x08 kicked, 0x10 banned)
	if not is_host and is_online:
		var owner_id: int = int(_steam.getLobbyOwner(lobby_id))
		var left_flags: int = 0x02 | 0x04 | 0x08 | 0x10
		if owner_id == 0 or (changed_id == owner_id and (chat_state & left_flags) != 0):
			leave("Host left the Steam lobby.")


func _on_steam_lobby_match_list(lobbies: Array) -> void:
	var seen: Dictionary = {}
	for entry in _pending_lobbies:
		seen[int(entry.get("lobby_id", 0))] = true

	for raw_id in lobbies:
		var lobby_id: int = int(raw_id)
		if seen.has(lobby_id):
			continue
		seen[lobby_id] = true
		var host_name: String = str(_steam.getLobbyData(lobby_id, LOBBY_KEY_NAME))
		if host_name.is_empty():
			host_name = "Lobby %d" % lobby_id
		_pending_lobbies.append({
			"lobby_id": lobby_id,
			"name": host_name,
			"members": int(_steam.getNumLobbyMembers(lobby_id)),
			"source": "public",
		})

	lobbies_updated.emit(_pending_lobbies.duplicate())


func _on_steam_join_requested(lobby_id: int, _steam_id: int) -> void:
	join_steam_lobby(lobby_id, local_player_name)


# ------------------------------------------------------------------ Local / LAN backend

func host_local(player_name: String = "", port: int = -1) -> bool:
	leave("")
	var listen_port: int = port if port > 0 else config.default_port
	local_player_name = _clean_name(player_name if not player_name.is_empty() else local_player_name)

	var peer := ENetMultiplayerPeer.new()
	var err: Error = peer.create_server(listen_port, maxi(1, config.max_players - 1))
	if err != OK:
		_set_status("Local host failed on port %d (err %d)." % [listen_port, err])
		return false

	multiplayer.multiplayer_peer = peer
	backend_mode = BackendMode.LOCAL
	is_online = true
	is_host = true
	is_connecting = false
	_join_deadline_msec = 0
	_register_player(1, local_player_name, local_steam_id)
	_set_status("Hosting Local ENet on port %d" % listen_port)
	session_changed.emit()
	return true


func join_local(address: String, port: int = -1, player_name: String = "") -> bool:
	leave("")
	var target_ip: String = address.strip_edges()
	if target_ip.is_empty():
		target_ip = "127.0.0.1"
	var target_port: int = port if port > 0 else config.default_port
	local_player_name = _clean_name(player_name if not player_name.is_empty() else local_player_name)

	var peer := ENetMultiplayerPeer.new()
	var err: Error = peer.create_client(target_ip, target_port)
	if err != OK:
		_set_status("Local join failed to %s:%d (err %d)." % [target_ip, target_port, err])
		return false

	multiplayer.multiplayer_peer = peer
	backend_mode = BackendMode.LOCAL
	is_connecting = true
	_join_deadline_msec = Time.get_ticks_msec() + int(config.join_timeout_sec * 1000.0)
	_set_status("Connecting to %s:%d..." % [target_ip, target_port])
	session_changed.emit()
	return true


# ------------------------------------------------------------------ Leave / Cleanup

func leave(reason: String = "") -> void:
	var had_session: bool = is_online or is_connecting or current_lobby_id != 0 or backend_mode != BackendMode.NONE
	var old_players: Array = players.keys()

	if multiplayer.multiplayer_peer != null and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer):
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()

	if steam_available and _steam != null and current_lobby_id > 0:
		_steam.leaveLobby(current_lobby_id)

	current_lobby_id = 0
	backend_mode = BackendMode.NONE
	is_online = false
	is_host = false
	is_connecting = false
	_pending_steam_lobby_join = false
	_join_deadline_msec = 0
	players.clear()

	for peer_id in old_players:
		player_left.emit(int(peer_id))

	if not reason.is_empty():
		_set_status(reason)
	elif had_session:
		_set_status("Offline" if not steam_available else "Steam ready (%s, App %d)" % [local_steam_name, config.app_id])

	if had_session:
		session_closed.emit(reason)
		session_changed.emit()


# ------------------------------------------------------------------ MultiplayerAPI callbacks

func _on_peer_connected(_peer_id: int) -> void:
	# Wait for the client's _rpc_hello so we have its protocol version and player name.
	pass


func _on_peer_disconnected(peer_id: int) -> void:
	if not is_host:
		return
	if players.has(peer_id):
		var removed_name: String = str(players[peer_id].get("name", "Player"))
		players.erase(peer_id)
		player_left.emit(peer_id)
		_rpc_sync_roster.rpc(players)
		_set_status("%s left." % removed_name)
		session_changed.emit()


func _on_connected_to_server() -> void:
	is_connecting = false
	_join_deadline_msec = 0
	is_online = true
	is_host = false
	_set_status("Connected! Syncing roster...")
	_rpc_hello.rpc_id(1, config.protocol_version, local_player_name, local_steam_id)
	session_changed.emit()


func _on_connection_failed() -> void:
	leave("Connection failed.")


func _on_server_disconnected() -> void:
	leave("Disconnected from host.")


# ------------------------------------------------------------------ Handshake & Roster RPCs

@rpc("any_peer", "call_remote", "reliable")
func _rpc_hello(protocol_version: int, player_name: String, steam_id: int) -> void:
	if not is_host:
		return
	var sender_id: int = multiplayer.get_remote_sender_id()
	if protocol_version != config.protocol_version:
		if multiplayer.multiplayer_peer != null:
			multiplayer.multiplayer_peer.disconnect_peer(sender_id, true)
		return

	var clean_name: String = _clean_name(player_name)
	var info: Dictionary = _register_player(sender_id, clean_name, steam_id)
	_rpc_sync_roster.rpc(players)
	_set_status("%s joined (%d/%d)." % [info["name"], players.size(), config.max_players])
	session_changed.emit()


@rpc("authority", "call_local", "reliable")
func _rpc_sync_roster(roster: Dictionary) -> void:
	if is_host:
		return

	var old_ids: Dictionary = players.duplicate()
	var new_ids: Dictionary = {}
	for key in roster.keys():
		new_ids[int(key)] = roster[key]

	players = new_ids

	for old_id in old_ids.keys():
		if not players.has(old_id):
			player_left.emit(int(old_id))

	for new_id in players.keys():
		if not old_ids.has(new_id):
			player_joined.emit(int(new_id), players[new_id])

	session_changed.emit()


func _register_player(peer_id: int, player_name: String, steam_id: int) -> Dictionary:
	var slot: int = _next_free_slot()
	var info: Dictionary = {
		"id": peer_id,
		"name": player_name,
		"steam_id": steam_id,
		"slot": slot,
	}
	players[peer_id] = info
	player_joined.emit(peer_id, info)
	return info


func _next_free_slot() -> int:
	var used: Dictionary = {}
	for info in players.values():
		used[int(info.get("slot", -1))] = true
	var slot: int = 0
	while used.has(slot):
		slot += 1
	return slot


func _clean_name(raw: String) -> String:
	var s: String = raw.strip_edges()
	if s.is_empty():
		s = "Player"
	if s.length() > config.max_name_length:
		s = s.substr(0, config.max_name_length)
	return s


func _set_status(text: String) -> void:
	status_text = text
	status_changed.emit(text)
