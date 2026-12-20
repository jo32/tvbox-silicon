# 小说 AI 语音朗读（#8192）

阅读器的「朗读」默认使用本机 Kokoro 语音包或系统语音。本节说明如何使用自己的 AI Key，让小说通过小米 MiMo、豆包、OpenAI 或任意兼容服务朗读。

## 入口

打开小说 → 阅读器 → 朗读面板 → 点「音色」→ 列表底部「AI 语音」右侧的齿轮 → 进入设置。

## 配置项

| 项目 | 说明 |
|---|---|
| 服务商 | MiMo / Doubao / OpenAI / 自定义。选择后会自动填入下面三项的推荐值。 |
| 接口地址（Endpoint） | 服务根地址，不含具体路径。应用会按服务商补上路径。 |
| 模型名称（Model） | 豆包此项填写 Resource-Id（如 `seed-tts-2.0`）。 |
| 音色（Voice） | 音色 ID 或名称。 |
| API Key | 只保存在本机钥匙串（Keychain），不写入普通偏好设置，也不随 iCloud 同步；保存后输入框不再显示。留空表示沿用已保存的 Key。 |

各服务商的推荐值：

| 服务商 | 接口地址 | 模型 | 音色示例 | 实际请求路径 |
|---|---|---|---|---|
| MiMo | `https://api.xiaomimimo.com/v1` | `mimo-v2.5-tts` | `冰糖` | `/v1/chat/completions` |
| Doubao | `https://openspeech.bytedance.com` | `seed-tts-2.0` | `zh_female_vv_uranus_bigtts` | `/api/v3/tts/unidirectional` |
| OpenAI | `https://api.openai.com/v1` | `gpt-4o-mini-tts` | `alloy` | `/v1/audio/speech` |
| 自定义 | 你填写 | 你填写 | 你填写 | 按 OpenAI 兼容的 `/audio/speech` 调用 |

> 模型与音色 ID 会随服务商更新。若服务商调整了模型名或下线旧模型，请在设置里改成控制台中当前可用的值。

## 调用方式

三种协议形状不同，设置页只需填根地址：

- **OpenAI 兼容**：`POST {根地址}/audio/speech`，`Authorization: Bearer <Key>`，请求体 `model / input / voice / response_format=pcm`，成功时响应体是音频字节。
- **MiMo**：`POST {根地址}/chat/completions`，同时发送 `api-key` 与 `Bearer`，正文文本放在 `role=assistant` 的消息中，音频 Base64 位于 `choices[0].message.audio.data`。
- **Doubao**：`POST {根地址}/api/v3/tts/unidirectional`，使用 `X-Api-Key` / `X-Api-Resource-Id` / `X-Api-Request-Id`，返回逐行 JSON，音频 Base64 位于每行的 `data`；业务码非 0 视为失败。

返回的音频统一解码为 24 kHz 单声道采样，沿用现有播放引擎、缓存与逐句高亮，因此翻页、定时、锁屏控制都不变。每次请求最多发送 2000 个字符；阅读器按句朗读，通常远小于该上限。

## 错误提示

| 情况 | 提示 |
|---|---|
| 未填 Key / 接口地址 / 模型 / 音色 | 指明缺少哪一项，或提示检查接口地址（仅 https，http 仅限本机）。 |
| 401 / 403 | Key 被拒绝，提示在 AI 语音设置中检查。 |
| 400 / 404 / 405 / 415 / 422 | 服务不接受请求，提示检查接口地址、模型、音色。 |
| 429 | 服务繁忙或额度不足。 |
| 其他 5xx | 显示状态码，提示稍后重试。 |
| 返回无音频 / 无法解析 / 无法解码 | 区分「没有音频」「格式不兼容」「设备无法播放」，并给出检查方向。 |
| 网络不可达 / 请求取消 | 分别提示检查网络与「已取消」。 |

设置页的「测试语音」会发送一句短文本，成功即表示配置可用并保存；朗读过程中若服务报错，朗读会停止并在面板显示原因（与 Kokoro 失败的处理一致）。

## 验证用例

`Tests/TVCoreTests/NovelAISpeechTests.swift` 覆盖：

- 三种服务商请求构造：URL、鉴权头、`model / input / voice` 字段、MiMo 的 assistant 消息、Doubao 的 Resource-Id；
- 配置缺失与不安全地址（http 非本机）被拒绝；
- HTTP 状态码到错误类型的映射；
- OpenAI 二进制响应、MiMo JSON Base64、Doubao JSONL 拼接与业务码错误；
- 原始 PCM16 解码；
- 服务商预设完整性与协议映射。

这些用例不发起网络请求。本机为 Windows，无 Xcode/Swift 工具链，未做本地编译与真机验证；需由 CI 或维护者在 Apple 平台运行 `swift test` 与真机朗读验证。
