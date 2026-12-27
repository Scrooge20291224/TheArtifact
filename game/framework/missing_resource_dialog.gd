extends RefCounted

## 通用「找不到资源 xxx，无法加载！」/「无效的id:xxxx」弹窗：
## 所有 JSON 加载入口共用同一套提示。
##
## 配合 `ContentManifest.missing_of(任意根)` 使用：
##   var missing := ContentManifest.missing_of(root)
##   if not missing.is_empty():
##       MissingResourceDialog.show(self, missing, GameSession.return_scene)
##       return
##
## 缺资源时不建仿真、不摆场、不继续走半截数据；确认后原路返回（或只关掉弹窗）。

const ContentManifest = preload("res://game/framework/content_manifest.gd")


static func show(parent: Node, missing: PackedStringArray,
		return_scene: String = "",
		note: String = "返回上一界面，请检查内容目录。",
		on_close: Callable = Callable()) -> AcceptDialog:
	var msg := ContentManifest.message(missing)
	push_error("[content] %s" % msg)
	var dlg := AcceptDialog.new()
	dlg.title = "资源校验失败"
	dlg.dialog_text = "%s\n\n%s" % [msg, note] if not note.is_empty() else msg
	dlg.ok_button_text = "返回" if not return_scene.is_empty() else "知道了"
	var go_back := func() -> void:
		if on_close.is_valid():
			on_close.call()
		dlg.queue_free()
		if not return_scene.is_empty() and parent.is_inside_tree():
			parent.get_tree().change_scene_to_file(return_scene)
	dlg.confirmed.connect(go_back)
	dlg.canceled.connect(go_back)
	parent.add_child(dlg)
	dlg.popup_centered(Vector2i(540, 0))
	return dlg
