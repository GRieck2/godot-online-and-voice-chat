@tool
extends EditorPlugin

const AUTOLOAD_NAME := "VoiceManager"
const AUTOLOAD_PATH := "res://addons/dg_voice/voice_manager.gd"


func _enter_tree() -> void:
	add_autoload_singleton(AUTOLOAD_NAME, AUTOLOAD_PATH)
	if not bool(ProjectSettings.get_setting("audio/driver/enable_input", false)):
		ProjectSettings.set_setting("audio/driver/enable_input", true)
		ProjectSettings.save()


func _exit_tree() -> void:
	remove_autoload_singleton(AUTOLOAD_NAME)
