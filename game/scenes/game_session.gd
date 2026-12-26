extends RefCounted

## 对局会话（v0.0.5 重构 view 层）：主菜单 → 对局视图之间的一次性传递窗口。
##
## 为什么需要一个静态类：菜单和对局是两个场景，切换时整棵树都会释放，
## 没有任何节点能"活着"把选择带过去。autoload 太重（会常驻整个工程），
## 一份带 static var 的脚本就够了——脚本本体由 preload 持有，值跨场景存活。
##
## 以后加"带哪台车出击 / 难度 / 联机槽位"都往这里加字段，菜单写、对局读。

## 这一局加载的关卡 id。外部关卡文件（`external_file` 非空）时它只是占位：
## level_loader 会优先读 `ContentResolver.level_file()` 指的那个文件。
static var level_id: StringName = &"dock_demo"
## 外部关卡文件（绝对路径）。空 = 用内置关卡表。
static var external_file := ""
## 资源缺失/需要原路退回时回哪个场景。进关前由入口设置，默认主菜单。
static var return_scene := "res://game/scenes/main_menu.tscn"
