-- config.lua —— 游戏常量（纯 Lua Sim 的唯一数值来源）
return {
  FPS = 60,
  DT = 1 / 60,

  -- 棋盘（逻辑单位）
  COLS = 10,
  ROWS = 8,

  -- 玩家
  PLAYER_SPEED = 3.0,   -- 单位/秒
  PLAYER_R = 0.4,
  PLAYER_HP = 100,

  -- 敌人（每波从右侧进）
  ENEMY_SPEED = 1.2,
  ENEMY_R = 0.35,
  ENEMY_HP = 10,
  ENEMY_DMG = 1,

  -- 波次
  WAVE_GAP = 120,       -- 每 120 tick（2 秒）一波
  WAVE_UNITS = 3,
  WAVE_MAX = 6,         -- 最多同时存在的波数（超出不再刷）

  -- 技能
  ULT_R = 3.0, ULT_DMG = 8, ULT_CD = 120,
  WHIRL_R = 1.8, WHIRL_DMG = 4, WHIRL_CD = 60,
  KILL_RES = 2,         -- 每杀一只 +2 资源

  -- 基地
  BASE_HP = 100,

  -- 画布（逻辑 → 像素在 render_diag.geom 里）
  CANVAS_W = 640,
  CANVAS_H = 360,
  HUD_H = 40,
}
