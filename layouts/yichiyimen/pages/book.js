// 小说页: 标准区块, 章节列表优先
export default ({ page }) => VStack({ spacing: 16, align: "leading" },
  ["book", "heading", "actions", "about", "chapters"]
    .filter((n) => (page.sections ?? []).includes(n)).map((n) => Section(n)));
