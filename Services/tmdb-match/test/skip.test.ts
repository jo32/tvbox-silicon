import assert from "node:assert/strict";
import test from "node:test";
import { skipReason } from "../src/skip.ts";

test("adult video codes are skipped", () => {
  for (const title of ["MIAA-087 新任女教师", "FOCS-279 【中文】女仆", "FC2-PPV-1234567", "300MIUM-123", "CAWD884在邻居的垃圾屋"]) {
    assert.match(skipReason({ title }) ?? "", /adult video code/, title);
  }
});

test("explicit titles and adult categories are skipped", () => {
  assert.match(skipReason({ title: "巨乳少妇白衬衫加黑丝把你鸡巴骑软" }) ?? "", /adult video/);
  assert.match(skipReason({ title: "办公室的秘密", category: "国产自拍" }) ?? "", /adult video/);
  assert.match(skipReason({ title: "某部影片", category: "日本有码" }) ?? "", /adult video/);
});

test("short dramas are skipped only by their category", () => {
  assert.match(skipReason({ title: "婆婆被骗后，我靠演技拿回一切", category: "短剧" }) ?? "", /short drama/);
  assert.equal(skipReason({ title: "婆婆被骗后，我靠演技拿回一切" }), null);
  assert.equal(skipReason({ title: "《嫁金钗》：长剧短剧化，优缺点并存" }), null);
});

test("real films and series are looked up", () => {
  for (const title of [
    "风骚律师第二季", "屌丝男士第二季", "富贵逼人", "海角七号", "和机器人啪啪啪能算在经验次数里吗？", "换妻俱乐部",
    "无法隐藏的本能：偷拍", "老板家中出我妻", "千年女优", "赤裸羔羊", "贝瓦儿歌TOP100", "THX 1138", "K-19", "流浪地球2",
    "[伸冤人2 The Equalizer 2 2018][4K DIY简繁 中英双语字幕 杜比Atmos][HDH-458]", "斗破苍穹(2017)S05E192 4KWEB-DLAAC868.76MB",
    "爆炸开始 CSI-2024",
  ]) {
    assert.equal(skipReason({ title, category: "电视剧" }), null, title);
  }
});
