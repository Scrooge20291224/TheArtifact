extends RefCounted

## 战略模式那几屏（战略图 / 出击编队 / 装配间）共用的界面基线。
##
## 为什么要有它：这三屏各写了一套 `C_*` 与自己的面板/标签工厂，同一块面板三种底色，
## 改一次配色要追三个文件；而且照这个写法，下一屏一定还会再抄一份。
##
## 收进来的只有"跨屏必须一致"的东西：底色、文字、状态色、面板样式、标签。
## 某一屏特有的颜色（战略图的地形格/射程圈、装配间的接缝高亮）留在那一屏——
## 那些是**语义**，不是配色统一问题。

const BG := Color(0.055, 0.065, 0.085)
const PANEL := Color(0.095, 0.110, 0.135, 0.96)
const BORDER := Color(0.25, 0.32, 0.38)
const TEXT := Color(0.90, 0.92, 0.96)
const DIM := Color(0.62, 0.66, 0.74)
const OK := Color(0.42, 0.88, 0.55)
const WARN := Color(1.0, 0.78, 0.44)
const BAD := Color(0.96, 0.48, 0.42)
const PICK := Color(0.45, 0.66, 1.0)


## 面板：一像素描边 + 6 px 圆角 + 10 px 内边距。
static func panel_style(bg := PANEL) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = BORDER
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(6)
	sb.set_content_margin_all(10)
	return sb


## 铺满全屏的底色：压到最底层（`z_index = -2`），不拦鼠标。
## 不这么放的话，晚于画布节点加进来的不透明背景会盖住 2D 内容。
static func full_bg(parent: Node, color := BG) -> ColorRect:
	var bg := ColorRect.new()
	bg.color = color
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bg.z_index = -2
	parent.add_child(bg)
	return bg


## 一行文字：字号 + 文字色。**只造节点，不挂父节点**——挂到哪里由界面自己决定。
static func label(font_size: int, color := TEXT) -> Label:
	var lab := Label.new()
	lab.add_theme_font_size_override("font_size", font_size)
	lab.add_theme_color_override("font_color", color)
	return lab
