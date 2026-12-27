extends RefCounted

## 视图模型（NETPLAY L5）：HUD 只读这一份**纯数据**，不碰任何引擎对象。
##
## 单机时由 `view/view_builder.gd` 从真实现场读一遍拼出来；
## 联机时由网络快照填进**同一份结构**（字段名不变），HUD 一行都不用改。
##
## 铁律：这里只许出现数字 / 字符串 / Vector2 / 数组 / 字典。
## 不许出现 Node、RigidBody2D、模块对象——那等于把"直读引擎"换个地方藏起来。
##
## 快照能承载什么，这里就只能有什么。所以"提示文案 / 键位表"这类**表现层**的东西
## 不进视图模型：它们由 HUD 自己按关卡常量拼，跟服务器无关。

## 焦点 hub 有没有车。被打爆后为 false，但 HUD 仍要能显示结算行。
var has_vehicle := false

## 车型名（左上角第一行）
var model_name := ""

## 会话级读数：击杀 / 场上目标总数 / 累计析构数
var score := 0
var kills_goal := 0
var destroyed := 0

## 车体运动读数
var speed := 0.0
var drift := false
## 质心是**刚体局部坐标**，不是世界坐标：HUD 只念数字，不画位置
var com := Vector2.ZERO
var mass := 0.0
var inertia := 0.0
var omega := 0.0
var module_count := 0
var shape_count := 0

## 逐模块快照。每项（全是标量，联机时直接塞进快照字典）：
##   uid        int     跨帧稳定的模块标识
##   id         String  模块定义 id（显示用前 10 字符）
##   hp         float   当前血量（可能为负，读的时候自己 clip）
##   max_hp     float   满血
##   state      int     Types.State
##   active     bool    还在工作（is_active）
##   thrusters  bool    带推进器（出力控制台只列这些）
##   burns_fuel bool    耗油件（推进器或干扰机；出力控制台必列，2026-12-27 用户口径：
##                       「只要消耗了油，那油门的模块列表中必出现」）
##   output     float   这一块的出力限幅（0–1）
var modules: Array = []

## 总出力乘数（出力控制台读它；写走命令通道，见 `_set_output_scale`）
var output_scale := 1.0

## 燃料。has_fuel = false 表示这台车没油箱（不限燃料）
var has_fuel := false
var fuel_ratio := 0.0
## 满推还能跑多久（秒）
var fuel_left := 0.0

## 信号面板：**整棵逻辑树**上的端口表（纯数据，按刚体摊平成一串）。
## inputs 每项：{uid, module_id, port, source, state, default_label}
##   uid        输入槽所在模块的 uid（点一行改来源时用它定位）
##   source     这一路现在听谁的（"player.steer" / "core·drive" / "（未接入）" …）
##   state      override / broken / default / off —— 面板只用它上色
## outputs 每项：{uid, module_id, port, shape, semantic}
## 可选来源（下拉框的候选）**不在这里**：那是"改接线"的写路径，
## 点开下拉时才向引擎要一次，见 `_signal_pick_options()`。
var signal_inputs: Array = []
var signal_outputs: Array = []
## 面板标题：逻辑树上有多少模块 / 多少台刚体
var signal_module_total := 0
var signal_body_total := 0

## 信号面板的**全部模块清单**（2026-12-27 用户口径：带输入槽的排前面，
## 无输入的常开件——干扰机之类——也列出来、也能关）。
## 每项：{uid, module_id, enabled, has_input}；残骸不列（关一块废铁没有意义）。
var signal_modules: Array = []


## 取一块模块的快照，找不到返回空字典（HUD 用 is_empty 判断"已毁"）
func module(uid: int) -> Dictionary:
	for m in modules:
		if int(m["uid"]) == uid:
			return m
	return {}
