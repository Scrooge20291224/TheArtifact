extends RefCounted

## 联机诊断脚手架的总开关：高频诊断日志默认静音，排查问题时打开。
##
## 开法：跑之前设环境变量 `ARTIFACT_NET_DEBUG=1`，或临时在代码里
## `NetLog.verbose = true`。编辑器导出 exe 没控制台看不到 print，
## 真机排障主要靠 F6 诊断面板 + content_client 的落盘日志，这里只管
## 控制台噪音。
##
## 约定：错误（push_error）与一次性事件（进出房、审批、拒绝）不走这里，
## 永远打印；只有随时间反复刷的统计/明细走 v()。
##
## 用 preload 常量引用（项目惯例），不靠 class_name 全局类缓存。

static var verbose: bool = OS.get_environment("ARTIFACT_NET_DEBUG") == "1"


static func v(msg: String) -> void:
	if verbose:
		print(msg)
