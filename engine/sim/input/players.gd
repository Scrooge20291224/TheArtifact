class_name Players
extends RefCounted

## 玩家槽位表。只管理 InputFrame 归属，不认识核心，也不认识 Artifact。

var _frames: Array = []
## 核心 → 槽位 的绑定表。玩家 Hub 与"谁在写"之间的一道桥：
## 一块模块要拿默认输入，先沿逻辑树找到它的**根核心**，再由这张表取那个槽位的帧。
## 这里只存映射、不解释核心是什么——Players 仍然只认槽位。
var _slot_of_core := {}


func claim_slot() -> int:
	_frames.append(InputFrame.new())
	return _frames.size() - 1


func frame(slot: int) -> InputFrame:
	if slot < 0 or slot >= _frames.size():
		return InputFrame.new()
	return _frames[slot]


func set_frame(slot: int, f: InputFrame) -> void:
	if slot < 0 or slot >= _frames.size():
		return
	_frames[slot] = f


## 把一颗核心绑到槽位上：这颗核心这一组的默认输入从此读这个槽位的帧。
func bind_core(core, slot: int) -> void:
	if core == null:
		return
	_slot_of_core[core] = slot


func slot_of_core(core) -> int:
	return int(_slot_of_core.get(core, -1))


## 人走了：把核心从槽位表里摘掉。车要回收，映射不能留着悬空引用。
func unbind_core(core) -> void:
	if core != null:
		_slot_of_core.erase(core)


## 这颗核心绑定的槽位帧；没有绑定（无人兵器）返回 null，调用方据此回落到本刚体帧。
func frame_of_core(core):
	if core == null or not _slot_of_core.has(core):
		return null
	return frame(slot_of_core(core))
