# -*- coding: utf-8 -*-
"""序章武器能力定义（2026-12-30）：
六件确认武器（Abbot/Lockdown/Zeus/Bonesaw/Thunderclap/Faker）
+ 树屋曲射化学弹 + 派对客车 Carlos（含弹种与化学炮塔变体）。
全部复用现有机制，零新代码：
  直射/EMP = Weapon ability；激光 = Laser ability；
  玩家曲射 = Howitzer ability；NPC 曲射 = TurretAI lob（spg 样板）；
  毒云 = explode_dps 场拉长 lifetime（host_rules 上限 2.0s）。
原作出处（brigador.fandom.com，2026-12-30 查证）：
  - Carlos：Small Cannon，84mm 无后坐力炮（Carl Gustav 原型），sabot 穿甲、
    栓动单发 2.5s/发、穿弱中掩体、中 AoE；词条署名 -Efi。
  - Small 表：Bonesaw/Lockdown=机枪，Faker=小臼炮（miniature mortar）。
  - Abbot/Zeus/Thunderclap = Main 级主炮。
"""
import json, io, os

PATH = os.path.join(os.path.dirname(__file__), '..', 'game', 'data', 'units', 'modules.json')

def W():
    with io.open(PATH, encoding='utf-8') as f:
        return json.load(f)

d = W()
have = {m['id'] for m in d['modules']}
NEW = [
# ============ 弹种 ============
{
 "id": "core:abbot_shell", "label": "105mm 高爆弹",
 "comment": "Abbot 主炮的弹（shell_heavy 数据变体）：高爆为主、穿甲弱（pierce_ratio 压到 0.6），炸圈大。原作 wiki：'rear shot hits almost as hard as an Abbot'——单发重量级主炮弹。",
 "draw": {"polygon": [[-5,-4],[5,-4],[5,4],[-5,4]], "color": [1.0, 0.5, 0.2]},
 "sim": {"mass": 0.12, "armor": 60.0, "hp": 1.2, "grip_scale": 0.0,
  "ballistic": True, "air_drag": 0.8,
  "ricochet_limit_deg": 20.0, "ricochet_speed_keep": 0.9,
  "pierce_ratio": 0.6, "pierce_speed_keep": 0.8,
  "explode_radius": 150.0, "explode_dps": 600.0,
  "explode_lifetime": 0.15, "explode_impulse": 400.0}
},
{
 "id": "core:zeus_slug", "label": "Zeus 穿甲杆弹",
 "comment": "Zeus 主炮的弹：电磁穿甲杆，pierce_ratio 6.0 + speed_keep 0.99——一杆穿一列，末端小炸。原作 Main 级穿甲。",
 "draw": {"polygon": [[-6,-2.5],[6,-2.5],[6,2.5],[-6,2.5]], "color": [0.85, 0.9, 1.0]},
 "sim": {"mass": 0.06, "armor": 80.0, "hp": 1.0, "grip_scale": 0.0,
  "ballistic": True, "air_drag": 0.95,
  "ricochet_limit_deg": 12.0, "ricochet_speed_keep": 0.9,
  "pierce_ratio": 6.0, "pierce_speed_keep": 0.99,
  "explode_radius": 50.0, "explode_dps": 200.0,
  "explode_lifetime": 0.06, "explode_impulse": 150.0}
},
{
 "id": "core:carlos_sabot", "label": "84mm 穿甲弹",
 "comment": "Carlos 的弹（sabot）：原作 penetration 150 '穿弱中掩体' → pierce_ratio 4.0；中 AoE → 小炸圈。质量 0.05/装甲 65——物理伤害靠撞击规则涌现。",
 "draw": {"polygon": [[-5,-3],[5,-3],[5,3],[-5,3]], "color": [1.0, 0.85, 0.35]},
 "sim": {"mass": 0.05, "armor": 65.0, "hp": 1.0, "grip_scale": 0.0,
  "ballistic": True, "air_drag": 0.9,
  "ricochet_limit_deg": 15.0, "ricochet_speed_keep": 0.9,
  "pierce_ratio": 4.0, "pierce_speed_keep": 0.98,
  "explode_radius": 80.0, "explode_dps": 320.0,
  "explode_lifetime": 0.1, "explode_impulse": 120.0}
},
{
 "id": "core:chem_shell", "label": "化学榴弹",
 "comment": "树屋的曲射化学弹：grenade 抛射弹（sprayer/grenade 同款弹体物理），毒云 = explode_dps 场把 lifetime 拉满到 host_rules 上限 2.0s——滞留化学云，零新机制。病绿色示毒。",
 "draw": {"polygon": [[-5,-5],[5,-5],[5,5],[-5,5]], "color": [0.45, 0.9, 0.3]},
 "sim": {"mass": 0.4, "armor": 15.0, "hp": 1.5, "grip_scale": 0.0,
  "ballistic": True, "grenade": True, "gravity": 800.0,
  "projectile_lifetime": 8.0,
  "ricochet_limit_deg": 0.0, "pierce_ratio": 0.0,
  "explode_radius": 210.0, "explode_dps": 130.0,
  "explode_lifetime": 2.0, "explode_impulse": 60.0}
},
# ============ 武器 ============
{
 "id": "core:abbot", "label": "Abbot 105mm 加农炮", "material": "weapon",
 "mount": {"ports": [{"id": "front", "angle": 0}, {"id": "rear", "angle": 180}]},
 "comment": "原作 Main 级 105mm 加农炮（SNC 制式），张伟主炮：高爆为主、穿甲弱，单发重量级。直射 Weapon 能力，玩家鼠标瞄准。",
 "draw": {"polygon": [[-26,-11],[0,-11],[36,-4],[36,4],[0,11],[-26,11]], "color": [1.0, 0.5, 0.2]},
 "sim": {"mass": 2.6, "armor": 14.0, "hp": 60.0,
  "abilities": [{"type": "weapon", "bullet": "core:abbot_shell",
   "cooldown": 1.3, "bullet_speed": 950.0, "spread_deg": 0.8,
   "muzzle_offset": [38, 0]}]},
 "wiring": {"inputs": [{"id": "trigger", "semantic": "fire"}],
  "outputs": [{"id": "muzzle", "semantic": "muzzle_speed", "shape": "point"},
   {"id": "damaged", "semantic": "damaged"}, {"id": "destroyed", "semantic": "destroyed"}]}
},
{
 "id": "core:lockdown", "label": "Lockdown 15mm 电荷放射机枪", "material": "weapon",
 "mount": {"ports": [{"id": "front", "angle": 0}, {"id": "rear", "angle": 180}]},
 "comment": "原作 Small 机枪（ESD 电荷放射），张伟副武器：发 core:emp_round，机炮射速灌干扰条——封绝/打断拔河/切断链路走既有规则，无 EMP 专用分支。物理伤害由弹体质量天然很小。",
 "draw": {"polygon": [[-22,-13],[22,-13],[22,13],[-22,13]], "color": [0.55, 0.85, 1.0]},
 "sim": {"mass": 1.1, "armor": 12.0, "hp": 40.0,
  "abilities": [{"type": "weapon", "bullet": "core:emp_round",
   "cooldown": 0.18, "bullet_speed": 560.0, "spread_deg": 2.0,
   "muzzle_offset": [26, 0]}]},
 "wiring": {"inputs": [{"id": "trigger", "semantic": "fire"}],
  "outputs": [{"id": "muzzle", "semantic": "muzzle_speed", "shape": "point"},
   {"id": "damaged", "semantic": "damaged"}, {"id": "destroyed", "semantic": "destroyed"}]}
},
{
 "id": "core:zeus", "label": "Zeus 穿甲炮", "material": "weapon",
 "mount": {"ports": [{"id": "front", "angle": 0}, {"id": "rear", "angle": 180}]},
 "comment": "原作 Main 级电磁穿甲，队友A（Hugh 配装）主炮：高初速穿甲杆，一杆穿一列车队。",
 "draw": {"polygon": [[-30,-9],[4,-9],[34,-3.5],[34,3.5],[4,9],[-30,9]], "color": [0.85, 0.9, 1.0]},
 "sim": {"mass": 2.2, "armor": 14.0, "hp": 55.0,
  "abilities": [{"type": "weapon", "bullet": "core:zeus_slug",
   "cooldown": 1.6, "bullet_speed": 1600.0, "spread_deg": 0.4,
   "muzzle_offset": [36, 0]}]},
 "wiring": {"inputs": [{"id": "trigger", "semantic": "fire"}],
  "outputs": [{"id": "muzzle", "semantic": "muzzle_speed", "shape": "point"},
   {"id": "damaged", "semantic": "damaged"}, {"id": "destroyed", "semantic": "destroyed"}]}
},
{
 "id": "core:bonesaw", "label": "Bonesaw 骨锯机枪", "material": "weapon",
 "mount": {"ports": [{"id": "front", "angle": 0}, {"id": "rear", "angle": 180}]},
 "comment": "原作 Small 机枪（Corvid），队友A 副武器 / Arlo 双持×2：高射速弹雨，原作攻略证实连发能持续打断盾充能（'Two Bonesaws can even stop some enemies from moving forwards'）。",
 "draw": {"polygon": [[-24,-11],[24,-11],[24,11],[-24,11]], "color": [0.95, 0.75, 0.35]},
 "sim": {"mass": 1.0, "armor": 10.0, "hp": 36.0,
  "abilities": [{"type": "weapon", "bullet": "core:bullet",
   "cooldown": 0.11, "bullet_speed": 900.0, "spread_deg": 2.5,
   "muzzle_offset": [26, 0]}]},
 "wiring": {"inputs": [{"id": "trigger", "semantic": "fire"}],
  "outputs": [{"id": "muzzle", "semantic": "muzzle_speed", "shape": "point"},
   {"id": "damaged", "semantic": "damaged"}, {"id": "destroyed", "semantic": "destroyed"}]}
},
{
 "id": "core:thunderclap", "label": "Thunderclap 电震激光", "material": "weapon",
 "mount": {"ports": [{"id": "front", "angle": 0}, {"id": "rear", "angle": 180}]},
 "comment": "原作 Main 级电击武器，队友B（Marie 配装）主炮：Laser 能力持续光束，被墙挡（blocked_by_walls）——沿模块前向照射，AI 站桩朝敌即用。",
 "draw": {"polygon": [[-24,-12],[24,-12],[24,12],[-24,12]], "color": [0.45, 0.7, 1.0]},
 "sim": {"mass": 1.6, "armor": 10.0, "hp": 45.0,
  "abilities": [{"type": "laser", "dps": 170.0, "length": 480.0, "width": 12.0,
   "muzzle_offset": [26, 0], "blocked_by_walls": True}]},
 "wiring": {"inputs": [{"id": "trigger", "semantic": "fire"}],
  "outputs": [{"id": "damaged", "semantic": "damaged"}, {"id": "destroyed", "semantic": "destroyed"}]}
},
{
 "id": "core:faker", "label": "Faker 小臼炮", "material": "weapon",
 "mount": {"ports": [{"id": "front", "angle": 0}, {"id": "rear", "angle": 180}]},
 "comment": "原作 Small 级迫击炮（'a miniature mortar'），队友B 副武器：Howitzer 能力抛射越墙，够不着退化直射。初速 520 → 平地射程上限 v0²/g ≈ 338（小臼炮短射程）。注意：Howitzer 瞄准读鼠标（玩家用）；NPC/队友用 TurretAI lob 变体（见 core:chem_turret 的做法）。",
 "draw": {"polygon": [[-22,-13],[6,-13],[28,-5],[28,5],[6,13],[-22,13]], "color": [0.7, 0.6, 0.35]},
 "sim": {"mass": 1.0, "armor": 12.0, "hp": 45.0,
  "abilities": [{"type": "howitzer", "bullet": "core:grenade",
   "bullet_direct": "core:shell_grenade_flat",
   "cooldown": 1.1, "bullet_speed": 520.0, "gravity": 800.0,
   "muzzle_offset": [30, 0]}]},
 "wiring": {"inputs": [{"id": "trigger", "semantic": "fire"}],
  "outputs": [{"id": "muzzle", "semantic": "muzzle_speed", "shape": "point"},
   {"id": "damaged", "semantic": "damaged"}, {"id": "destroyed", "semantic": "destroyed"}]}
},
{
 "id": "core:carlos", "label": "Carlos 84mm 无后坐力炮", "material": "weapon",
 "mount": {"ports": [{"id": "front", "angle": 0}, {"id": "rear", "angle": 180}]},
 "comment": "原作 Small Cannon（Carl Gustav 84mm 无后坐力炮原型），派对客车（Party Van）主武器：sabot 穿甲、栓动单发 2.5 秒/发、' Quiet Report / Very Loud'（出膛安静落点巨响）、能穿弱中掩体。词条署名 -Efi——曾爱菲的枪。",
 "draw": {"polygon": [[-26,-9],[2,-9],[30,-3.5],[30,3.5],[2,9],[-26,9]], "color": [1.0, 0.85, 0.35]},
 "sim": {"mass": 1.4, "armor": 12.0, "hp": 45.0,
  "abilities": [{"type": "weapon", "bullet": "core:carlos_sabot",
   "cooldown": 2.5, "bullet_speed": 1100.0, "spread_deg": 0.5,
   "muzzle_offset": [32, 0]}]},
 "wiring": {"inputs": [{"id": "trigger", "semantic": "fire"}],
  "outputs": [{"id": "muzzle", "semantic": "muzzle_speed", "shape": "point"},
   {"id": "damaged", "semantic": "damaged"}, {"id": "destroyed", "semantic": "destroyed"}]}
},
{
 "id": "core:chem_turret", "label": "化学迫击炮塔", "material": "weapon",
 "mount": {"ports": [{"id": "front", "angle": 0}, {"id": "rear", "angle": 180}]},
 "comment": "树屋重坦的主炮（turret_base 变体，性能随损曲线沿用）：TurretAI + lob=true——NPC 隔墙解高低角抛射毒云（spg 自行火炮同款机制）。初速 720 → 平地射程上限 ≈ 648，range_max 700。挂上就能用，无需逐车覆盖 ability。",
 "draw": {"polygon": [[-14,-10],[12,-10],[16,0],[12,10],[-14,10],[-16,0]],
  "color": [0.45, 0.62, 0.38], "barrel_len": 26.0, "barrel_width": 12.0},
 "sim": {"performance_scaling": True, "performance_curve": [
   {"hp": 1.0, "scale": 1.0}, {"hp": 0.75, "scale": 0.8},
   {"hp": 0.5, "scale": 0.6}, {"hp": 0.25, "scale": 0.35}],
  "mass": 2.0, "armor": 12.0, "hp": 55.0,
  "abilities": [{"type": "turret_ai", "turret_mount": True,
   "turret_rate_deg": 120.0, "use_radar": False,
   "bullet": "core:chem_shell", "bullet_speed": 720.0,
   "fire_interval": 3.2, "range_max": 700.0,
   "aim_tolerance_deg": 3.0, "spread_deg": 1.5,
   "lob": True, "lob_gravity": 800.0}]},
 "wiring": {"outputs": [{"id": "damaged", "semantic": "damaged"},
   {"id": "destroyed", "semantic": "destroyed"}]}
},
]

added = []
for e in NEW:
    if e['id'] in have:
        print('已存在，跳过', e['id'])
        continue
    d['modules'].append(e)
    added.append(e['id'])

with io.open(PATH, 'w', encoding='utf-8', newline='\n') as f:
    json.dump(d, f, ensure_ascii=False, indent=1)
    f.write('\n')
print('新增', len(added), '条:', ', '.join(added))
print('主表总数', len(d['modules']))
