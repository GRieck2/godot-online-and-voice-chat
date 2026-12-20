@tool
extends EditorPlugin

const AUTOLOAD_NAME := "NetSession"
const AUTOLOAD_PATH := "res://addons/dg_multiplayer/net_session.gd"


func _enter_tree() -> void:
	add_autoload_singleton(AUTOLOAD_NAME, AUTOLOAD_PATH)


func _exit_tree() -> void:
	remove_autoload_singleton(AUTOLOAD_NAME)
