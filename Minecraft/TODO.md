# Minecraft 待办

换 Minecraft 版本时，把旧实例里还能用的东西迁到新实例。先做 Linux 上的命令行工具。

## 先做

1. **认实例目录**
   - 官方启动器的 `~/.minecraft`
   - 版本隔离目录 `versions/<版本>/`
   - 之后再加 Prism 这类每个实例单独一个目录的启动器
2. **先备份再改**
   - 迁移前备份目标实例里将被覆盖的文件
   - 能按这次备份退回
3. **迁原版设置**
   - `options.txt`
   - `servers.dat`
   - `hotbar.nbt`（有才拷）
4. **迁模组配置**
   - 整份复制 `config/`
   - 同时复制 `defaultconfigs/`（有才拷）
   - 不改写各个模组自己的配置格式，交给新版本模组自己读取旧文件
5. **迁不在 config 里的模组数据**
   - Xaero 设置：`config/xaero/`，以及旧路径 `config/xaerominimap.txt`、`config/xaeroworldmap.txt`
   - Xaero 路径点：`xaero/minimap/`，旧路径 `XaeroWaypoints/`
   - Xaero 世界地图：`xaero/world-map/`，旧路径 `XaeroWorldMap/`
   - JourneyMap：`journeymap/`
   - 其它在游戏根目录、又不是原版目录的模组数据，先列出来，再决定是否复制
6. **换版本时同步 mod**
   - 按目标实例的 Minecraft 版本和加载器，下载对应构建
   - 优先调用现成工具，不自己重写 Modrinth / CurseForge 下载
   - 新版本还没有构建的 mod 单独列出来，不悄悄丢掉
7. **迁移结果**
   - 先给出将要复制、下载、跳过的清单
   - 做完后明确写出成功或失败
   - 服务器地址或存档名对不上的 Xaero 目录要单独列出

## 后做

8. 资源包、光影包
9. 单人存档 `saves/`，默认不迁，要迁时先备份
10. 服务端：`server.properties`、白名单、管理员名单，以及服务端的模组数据和世界
11. 同一版本下，把配置同步到另一个实例

## 先不做

- 给每个模组翻译配置键
- 自己实现一套完整的 mod 下载器和依赖求解
- 图形界面
- Windows 启动器专用逻辑

## 还没定

- 默认启动器：官方启动器、版本隔离，还是 Prism
- 加载器：Fabric、Forge，还是都要
- 客户端先做，还是客户端和服务端一起做
- mod 同步是调用 ferium，还是只生成清单、由你自己更新
