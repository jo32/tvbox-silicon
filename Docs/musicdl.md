# musicdl 音乐源

在「音乐设置 → 音乐扩展」中添加一个 Python 源。iPhone、iPad 和 Mac 可以选择本地文件或粘贴链接，Apple TV 可以粘贴链接。支持 HTTP(S) 文件直链和 GitHub 单文件页面。请只运行你信任的脚本，导入时会执行脚本来确认它提供的音乐客户端。

## 试用

1. 从 [musicdl 源目录](https://github.com/CharlesPikachu/musicdl/tree/e204b2e2c3592d577b8e8443a407a2819dc07882/musicdl/modules/sources) 选择一个平台，复制单个文件的地址，例如 [Audius](https://github.com/CharlesPikachu/musicdl/blob/e204b2e2c3592d577b8e8443a407a2819dc07882/musicdl/modules/sources/audius.py) 或 [ccMixter](https://github.com/CharlesPikachu/musicdl/blob/e204b2e2c3592d577b8e8443a407a2819dc07882/musicdl/modules/sources/ccmixter.py)。目录、包初始化文件和基类文件不能作为音乐源。
2. 将地址粘贴到「音乐扩展」中并添加。导入成功后，在音乐搜索中输入 `piano`，打开一条结果试听。音乐源可以在同一处停用、重新启用或删除。
3. 已收藏的歌曲会保留搜索词、页码和歌曲标识。播放地址过期或应用重启后，映匣会重新查询同一页并按标识查找歌曲。若源站调整了排序，原来的歌曲可能已不在该页，可重新搜索。

## 支持范围

- 支持单个 `BaseMusicClient` 子类提供的歌曲搜索、分页和 HTTP(S) 音频播放。现有 Listenify 扩展和洛雪音源继续使用各自的入口。musicdl 的桌面下载、转码、登录、加密媒体、歌单解析和榜单不在本接口范围内。
- 映匣不内置平台源。部分脚本会引用平台辅助模块。首次导入时，宿主会按需从 GitHub 获取[固定版本的模块](https://github.com/CharlesPikachu/musicdl/tree/e204b2e2c3592d577b8e8443a407a2819dc07882/musicdl/modules/utils)，校验 SHA-256 后缓存。读取缓存时再次校验。
- 当前参考版本中，Apple Music、TIDAL 和 YouTube 的原版脚本需要额外的依赖，暂不支持。其他源也可能受网络、站点限流、账号要求、可用地区或设备依赖影响。导入成功仅说明客户端可初始化，具体歌曲以播放时的探测结果为准。

## 验证

在项目根目录运行 `python3 -B Scripts/test-python-music.py` 执行离线宿主测试。安装了 Apple 工具链的开发机还可运行 `swift test --filter 'musicdl|musicPythonHost|musicExtension'` 检查音乐扩展、同步和宿主协议。
