class_name InputSource
extends RefCounted

## 输入来源：只产出一个 InputFrame，不认识装配体、不认识推进器。

func poll(_delta: float) -> InputFrame:
	return InputFrame.new()
