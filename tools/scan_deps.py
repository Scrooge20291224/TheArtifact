# 【临时工具】打印 units JSON 的依赖关系：车辆 build → 模块 id；关卡 → 车辆/npc。
import json
import os

BASE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'game', 'data')


def load(rel):
    return json.load(open(os.path.join(BASE, rel), encoding='utf-8'))


mods = []
mod_dir = os.path.join(BASE, 'modules')
for fn in sorted(os.listdir(mod_dir)):
    if fn.endswith('.json'):
        mods.append(json.load(open(os.path.join(mod_dir, fn), encoding='utf-8')))
vehicles = load('units/vehicles.json')['vehicles']
npcs = load('units/npcs.json')

mod_ids = {m['id'] for m in mods}
print('== vehicles.json -> 模块引用 ==')
for v in vehicles:
    build = json.dumps(v, ensure_ascii=False)
    used = sorted({mid for mid in mod_ids if mid.split(':')[1] in build
                   or mid in build})
    print(v['id'], '->', used)

print()
print('== npcs.json 结构 ==')
print('ai_kinds:', [k.get('id', k) for k in npcs.get('ai_kinds', [])])
print('relations:', npcs.get('relations'))
for n in npcs.get('npcs', []):
    print('npc', n.get('id'), '->', {k: v for k, v in n.items()
          if k in ('vehicle', 'kind', 'ai', 'loadout')})

print()
print('== levels -> npc/vehicle 引用 ==')
lvdir = os.path.join(BASE, 'levels')
for fn in sorted(os.listdir(lvdir)):
    if not fn.endswith('.json'):
        continue
    txt = open(os.path.join(lvdir, fn), encoding='utf-8').read()
    ref_v = [v['id'] for v in vehicles if v['id'] in txt]
    ref_n = [n.get('id') for n in npcs.get('npcs', []) if n.get('id') and n['id'] in txt]
    print(fn, 'vehicles:', ref_v, 'npcs:', ref_n)
