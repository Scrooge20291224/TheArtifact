# 【一次性工装】正式内容与测试工装分家（2026-12-30 用户需求）。
# 【已退役】2027-01-01 统一模块目录后主表已拆成 game/data/modules/*.json，
# 本脚本不再可跑，只留档。复活归档件 = 把 archive JSON 拷成统一目录单文件（补 id）。
#  - modules.json：保留正式内容 + 现役机制依赖，其余武器/传感器/遗留 demo 件归档；
#  - vehicles.json / npcs.json：测试靶车/靶位拆到 game/data/test/（加载器可选合并）；
#  - 测试关卡 → tools/tests/levels/；测试蓝图 → game/data/test/builds/；mod 样例 → game/data/test/mods/。
# 只移动，不删除；归档文件保留原 schema 便于随时捞回。
import json
import os
import shutil

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GD = os.path.join(ROOT, 'game', 'data')
UNITS = os.path.join(GD, 'units')

KEEP_MODULES = {
    # 弹种（底层，正式武器与序章六武器都要克隆它们）
    'bullet', 'bullet_air', 'fulton_bomb', 'fulton', 'shell_heavy', 'shell_semiauto',
    'shell_semiauto_air', 'ciws_bullet', 'ciws_bullet_air', 'emp_round', 'grenade',
    'shell_grenade_flat', 'shell_pellet', 'shell_bouncer',
    # 结构件
    'hull_track', 'hull_hover', 'turret_base', 'skirt', 'glacis', 'armor_L',
    'turret_offset', 'crane', 'engine_deck',
    # 武器能力样板（w1 直射 / w3 炮塔 / w4 半自动——后两件 player_demo 在用）
    'w1_cannon', 'w3_ciws_turret', 'w4_semiauto',
    # 电子战 / 无线（player_demo 与 e7/e9 靶车链路在用）
    'wl1_link', 'hacker', 'osc_struggle',
    # demo 车体（player_demo 出厂清单在用）
    'demo_hull', 'demo_skirt', 'demo_glacis', 'demo_cannon',
    # 进化机制原生体（evolutions.json 引用，现役机制）
    'drone_hull', 'drone_hull_scout', 'drone_hull_assault', 'drone_hull_heavy',
    'demo_wedge',
}

KEEP_VEHICLES = {'scout', 'mbt', 'ifv', 'spg', 'aa', 'bulwark', 'player_demo'}
KEEP_NPCS = {'hunter_scout', 'hunter_ifv', 'hunter_mbt', 'hunter_spg',
             'hunter_aa', 'hunter_bulwark'}


def load(rel):
    return json.load(open(os.path.join(ROOT, rel), encoding='utf-8'))


def save(rel, doc):
    p = os.path.join(ROOT, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, 'w', encoding='utf-8', newline='\n') as f:
        json.dump(doc, f, ensure_ascii=False, indent=1)
    print('写出', rel)


# ---- 1. modules.json 三分：主表 / 无（测试件全数归档） ----
mods = load('game/data/units/modules.json')
keep, gone = [], []
for m in mods['modules']:
    bare = m['id'].split(':')[1]
    (keep if bare in KEEP_MODULES else gone).append(m)
assert len(keep) + len(gone) == len(mods['modules']), '有 id 不在清单里'
mods['comment'] += '【2026-12-30 分家】测试/搁置条目移至 data/archive/units/modules_archive.json（加载器不读，仅存档备查）。'
save('game/data/units/modules.json', mods)
arc = {'schema': mods.get('schema', 1),
       'comment': 'modules.json 归档件（2026-12-30 分家）：武器/传感器/遗留 demo 件。'
                  '加载器不读本文件；要复活某件把它拷回 modules.json 即可。',
       'modules': gone}
save('game/data/archive/units/modules_archive.json', arc)
print('modules 主表 %d 条，归档 %d 条' % (len(keep), len(gone)))

# ---- 2. vehicles.json 两分 ----
veh = load('game/data/units/vehicles.json')
vk, vt = [], []
for v in veh['vehicles']:
    (vk if v['id'] in KEEP_VEHICLES else vt).append(v)
veh['comment'] += '【2026-12-30 分家】测试靶车移至 data/test/vehicles_test.json（加载器可选合并）。'
save('game/data/units/vehicles.json', veh)
save('game/data/test/vehicles_test.json', {
    'schema': veh.get('schema', 1),
    'comment': '测试靶车（TESTPLAN 手测/回归测试工装）。VehiclePrefabs 可选合并本文件，'
               '正式内容不要引用这里的 id。',
    'vehicles': vt})
print('vehicles 主表 %d，测试 %d' % (len(vk), len(vt)))

# ---- 3. npcs.json 两分 ----
np = load('game/data/units/npcs.json')
nk, nt = [], []
for n in np['npcs']:
    (nk if n['id'] in KEEP_NPCS else nt).append(n)
np['comment'] += '【2026-12-30 分家】测试靶位移至 data/test/npcs_test.json（加载器可选合并）。'
save('game/data/units/npcs.json', np)
save('game/data/test/npcs_test.json', {
    'schema': np.get('schema', 1),
    'comment': '测试靶位（TESTPLAN 56/57 系列手测工装）。level_loader / player_fleet 可选合并。',
    'npcs': nt})
print('npcs 主表 %d，测试 %d' % (len(nk), len(nt)))

# ---- 4. 测试关卡 → tools/tests/levels ----
lv_dir = os.path.join(GD, 'levels')
t_lv = os.path.join(ROOT, 'tools', 'tests', 'levels')
os.makedirs(t_lv, exist_ok=True)
KEEP_LEVELS = {'prologue.json'}
moved = 0
for fn in os.listdir(lv_dir):
    if fn in KEEP_LEVELS or not fn.endswith('.json'):
        continue
    shutil.move(os.path.join(lv_dir, fn), os.path.join(t_lv, fn))
    moved += 1
print('测试关卡移动 %d 个 → tools/tests/levels/' % moved)

# ---- 5. builds → data/test/builds；mods 样例 → data/test/mods ----
for src_rel, dst_rel in [
        ('game/data/builds', 'game/data/test/builds'),
        ('game/data/mods/dock_siege.json', 'game/data/test/mods/dock_siege.json')]:
    src = os.path.join(ROOT, src_rel)
    dst = os.path.join(ROOT, dst_rel)
    if not os.path.exists(src):
        print('跳过（不存在）', src_rel)
        continue
    os.makedirs(dst, exist_ok=True)
    if os.path.isdir(src):
        for fn in os.listdir(src):
            shutil.move(os.path.join(src, fn), os.path.join(dst, fn))
        os.rmdir(src)
    else:
        shutil.move(src, dst)
    print('移动', src_rel, '→', dst_rel)

print('完成')
