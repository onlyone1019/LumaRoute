# LumaRoute 纯矢量菜单栏图标

当前菜单栏图标为与 LumaRoute 应用图标一致的原创「`L` 路由折线 + 右上镂空节点」纯矢量 template 图标。

- 运行时由 `Sources/LumaRoute/App/MenuBarRateLayout.swift` 通过 CoreGraphics 矢量路径直接按屏幕缩放倍率绘制，自动适配浅色与深色菜单栏（`isTemplate = true`）。
- 静态参考产物 `LumaRoute-menu-icon.png`（18×18）与 `LumaRoute-menu-icon@2x.png`（36×36）可通过以下命令重新生成：

```sh
swift script/build_menu_icon.swift
```

历史素材来源声明保留在 [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md)。LumaRoute 自有素材按根目录 MIT 提供，署名 `onlyone1019`。
