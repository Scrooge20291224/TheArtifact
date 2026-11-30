class_name Players
extends RefCounted

## 玩家槽位表。只管理 InputFrame 归属，不认识核心，也不认识 Artifact。

var _frames: Array = []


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
