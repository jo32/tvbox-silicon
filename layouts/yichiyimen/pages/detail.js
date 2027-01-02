// 标题页: 标准区块重排, 评分/观众前置, 剧集紧跟操作
export default ({ page }) => VStack({ spacing: 20, align: "leading" },
  ["art", "title", "facts", "actions", "ratings", "episodes", "overview", "audience", "cast", "crew", "related", "stills", "trailer", "notes", "about", "genres", "studios", "link", "loading", "failure"]
    .filter((n) => (page.sections ?? []).includes(n)).map((n) => Section(n)));
