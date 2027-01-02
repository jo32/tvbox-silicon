// 专辑页: 标准区块
export default ({ page }) => VStack({ spacing: 16, align: "leading" },
  ["header", "waiting", "songs", "about", "related"]
    .filter((n) => (page.sections ?? []).includes(n)).map((n) => Section(n)));
