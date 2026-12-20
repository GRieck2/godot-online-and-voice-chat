class_name DGNetConfig
extends Resource
## Configuration for the reusable DeliverGames GodotSteam multiplayer layer.

@export_group("Steam & Identity")
@export var app_id: int = 480
@export var game_tag: String = "dg_godot_online_skeleton"
@export var protocol_version: int = 1

@export_group("Session")
@export_range(2, 32) var max_players: int = 4
@export var default_port: int = 7777
@export var max_name_length: int = 18

@export_group("Timeouts")
## Steam relay cold routes can take well over 5 s.
@export var join_timeout_sec: float = 30.0
