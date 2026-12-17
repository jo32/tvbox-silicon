# Pull request standard · Pull request 规范

Every pull request, whether a person or a coding agent opens it, follows this page.

所有 pull request，不论是人还是编程助手（agent）提交的，都要遵守这份规范。

## 1. Two languages · 双语

Write the title and description in **English and Simplified Chinese**. Readers of this project use both.

- Title: English first, then Chinese, separated by ` · `. Example: `Add private scripts · 新增私有脚本`.
- Description: in each section, write the English paragraph first, then the Chinese one. Both say the same thing;
  neither is a summary of the other.
- Code, file paths, commands, setting keys and error messages stay as they are. Don't translate them.
- Names of things in the app use the words the app shows in that language (for example "Global Search" and
  「全局搜索」). Look them up in `Sources/TVCore/Resources/*.lproj/Localizable.strings`.

标题和描述都用**英文和简体中文**写，因为这个项目的读者两种语言都有。

- 标题：先英文，后中文，中间用 ` · ` 隔开。例如：`Add private scripts · 新增私有脚本`。
- 描述：每一节先写英文段落，再写中文段落。两段内容一致，不是一段概括另一段。
- 代码、文件路径、命令、设置项的 key 和报错信息保持原样，不翻译。
- App 里的名称用 App 在该语言下显示的文字（例如 "Global Search" 和「全局搜索」），可以在
  `Sources/TVCore/Resources/*.lproj/Localizable.strings` 里查。

## 2. What the description says · 描述要写什么

Use these sections, in this order. `.github/pull_request_template.md` has them ready.

按顺序写下面几节。`.github/pull_request_template.md` 里已经准备好了。

### Why · 为什么

The problem or need, and who has it. Link the issue (`Fixes #123`) if there is one. Say what happens today and why
that isn't good enough. A reader who knows nothing about the change should understand why it is worth doing.

要解决的问题或需求，以及谁遇到了它。有对应 issue 就附上（`Fixes #123`）。说明现在的情况，以及为什么不够好。
让完全不了解这个改动的人也能明白为什么值得做。

### How · 怎么做

How the change solves it: the approach, the main parts that changed, and choices a reviewer might question (and why
you made them). Mention what it deliberately does not do, and anything that could break for existing users or
sources.

改动是怎样解决问题的：思路、主要改了哪些部分，以及审阅者可能会质疑的取舍（和这样选的原因）。
也写清楚刻意没有做的事，以及对现有用户或片源可能有的影响。

### Checks · 测试

What you ran and what happened: `Scripts/verify.sh`, focused tests, the devices or simulators you tried. Say plainly
if something failed or was not checked.

跑了什么、结果如何：`Scripts/verify.sh`、针对性的测试、在哪些设备或模拟器上试过。
有失败或没测到的地方要直接写明。

No screenshots are needed. If you add a picture anyway, leave out personal data (real account names, cookies,
tokens, private subscription addresses, watch history), and never commit it to the pull request's own branch.

不需要截图。如果仍想附图，不要出现个人信息（真实账号名、cookie、token、私人订阅地址、观看记录），也不要提交到 PR 本身的分支里。

## 3. Example · 示例

```markdown
Fixes #4321

## Why · 为什么

Long episode titles are cut off in the Apple TV player's episode list, so people can't tell episodes apart.

Apple TV 播放器的选集列表里，较长的剧集标题会被截断，用户分不清是哪一集。

## How · 怎么做

Titles now wrap to two lines, and the row grows to fit. Rows keep one height per page so focus doesn't jump.

标题改为最多两行显示，行高随之增加。同一页的行高保持一致，避免焦点跳动。

## Checks · 测试

`Scripts/verify.sh` passed. Checked on the Apple TV 4K simulator with titles in English, Chinese and Korean.

`Scripts/verify.sh` 通过。在 Apple TV 4K 模拟器上用英文、中文和韩文标题检查过。
```
