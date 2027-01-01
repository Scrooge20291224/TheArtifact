# 【临时工具】统计测试类 id 在代码/场景/数据文件里的引用位置，用于内容分家。
import os

IDS = [
    'core:demo_hull', 'core:drone_hull', 'core:drone_hull_scout', 'core:drone_hull_assault',
    'core:drone_hull_heavy', 'core:demo_skirt', 'core:demo_glacis', 'core:demo_cannon',
    'core:demo_wedge', 'core:demo_hex_deck', 'core:demo_light_turret', 'core:demo_radar_mast',
    'core:demo_pod', 'core:demo_fin', 'core:demo_stern', 'core:demo_plate',
    'core:test_slug', 'core:wl1_link', 'core:osc_struggle', 'core:paint_round', 'core:sprayer',
    'core:m2_plate', 'core:m4_fuel',
    'player_demo', 'drone_v1', 'relay_drone', 'e7_orphan_target', 'e9_struggle_target',
    'probe_hover', 'pull_target', 's56_watcher_a', 's56_watcher_b',
    'stage55_heavy', 'stage55_light', 'e7_tool', 'e9_tool',
    'a1_flat', 'a2_ramp', 'a5c_brick_wall', 'arc_wall', 'c_sight', 'e5_pull_manual',
    'e6_springboard_manual', 'e7_emp_capture_manual', 'e9_fulton_manual', 'fall_damage',
    'mothership', 'platform_climb', 'stage55_fuel', 'stage56_vision', 'wall_ballistic',
    'dock_siege',
]

roots = []
for root, dirs, files in os.walk('.'):
    dirs[:] = [d for d in dirs if d not in ('.git', '.godot', 'addons')]
    for fn in files:
        if not fn.endswith(('.gd', '.json', '.tscn', '.cfg', '.md')):
            continue
        p = os.path.join(root, fn).replace('\\', '/')
        try:
            txt = open(p, encoding='utf-8', errors='ignore').read()
        except Exception:
            continue
        roots.append((p, txt))

for i in IDS:
    bare = i.split(':')[1] if ':' in i else i
    rs = []
    for p, txt in roots:
        if i in txt or ('"' + bare + '"') in txt or ("'" + bare + "'") in txt:
            # 跳过定义处（统一模块目录一文件一条 / 表文件）
            if ('game/data/modules/' in p) or \
               (base in ('vehicles.json', 'npcs.json') and ('game/data/units' in p)):
                continue
            rs.append(p)
    print(i, '->', len(rs), rs[:8])
