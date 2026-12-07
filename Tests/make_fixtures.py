from pathlib import Path
import json
import sys
import zipfile


directory = Path(sys.argv[1])
directory.mkdir(parents=True, exist_ok=True)


def write_archive(filename, members):
    with zipfile.ZipFile(directory / filename, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.comment = b"format interoperability fixture"
        for name, value in members.items():
            if isinstance(value, (dict, list)):
                value = json.dumps(value, ensure_ascii=False, separators=(",", ":"))
            archive.writestr(name, value)


def topic(identifier, title, **extra):
    return {"id": identifier, "class": "topic", "title": title, **extra}


def sheet(identifier, title, root, **extra):
    return {"id": identifier, "class": "sheet", "title": title, "rootTopic": root, **extra}


modern = [
    sheet(
        "sheet-a",
        "跨软件校验",
        topic(
            "root-a",
            "兼容性测试",
            structureClass="org.xmind.ui.map.unbalanced",
            children={
                "attached": [
                    topic("left", "第一支", notes={"plain": {"content": "原文件备注\n"}, "html": {"content": "<p>原文件备注</p>"}}),
                    topic("right", "第二支", href="xap:resources/说明.txt", labels=["原标签"], style={"properties": {"custom": "preserve"}}),
                ],
                "detached": [topic("floating", "自由主题", position={"x": 100, "y": 240})],
                "summary": [topic("summary", "概要文字")],
            },
            summaries=[{"id": "summary-record", "topicId": "summary", "range": "(0,1)", "class": "summary"}],
        ),
        relationships=[{"id": "line", "class": "relationship", "end1Id": "left", "end2Id": "right", "title": "有关"}],
    ),
    sheet("sheet-b", "旧工作表保留", topic("root-b", "仍然存在")),
]
modern_members = {
    "content.json": modern,
    "metadata.json": {"creator": {"name": "External fixture"}, "dataStructureVersion": "2", "unknown": [1, "opaque"]},
    "manifest.json": {"file-entries": {name: {} for name in ("content.json", "metadata.json", "resources/说明.txt")}},
    "resources/说明.txt": "这是兼容性测试附件",
    "other/opaque.dat": bytes(range(64)),
}
write_archive("modern-original.xmind", modern_members)

folded = topic("md-branch", "1. 步骤", branch="folded", href="https://example.org/a_(b)?q=1&v=2",
               labels=["发布", "待*确认*"], notes={"plain": {"content": "第一行\r\n\r\n第三行\n"}},
               children={"attached": [topic("md-child", "折叠里的子主题 🌿",
                   notes={"ops": {"ops": [{"insert": "富文本正文", "attributes": {"bold": True}}, {"insert": "\n"}]}})]})
write_archive("markdown-outline.xmind", {"content.json": [
    sheet("md-one", "计划 [A]", topic("md-root", "项目\r\n复盘", children={
        "detached": [topic("md-free", "自由主题")], "summary": [topic("md-summary", "概要")], "attached": [folded]})),
    sheet("md-two", "", topic("md-empty", "")),
]})
(directory / "markdown-expected.md").write_bytes(r"""# 计划 \[A\]

- 项目 复盘
  - [1\. 步骤](<https://example.org/a_(b)?q=1&v=2>) · 发布、待\*确认\*
    > 第一行
    >
    > 第三行
    - 折叠里的子主题 🌿
      > 富文本正文
  - 自由主题
  - 概要

---

# 未命名画布

- 未命名主题
""".encode("utf-8"))

legacy = """<?xml version="1.0" encoding="UTF-8"?>
<xmap-content xmlns="urn:xmind:xmap:xmlns:content:2.0" xmlns:xlink="http://www.w3.org/1999/xlink"
 xmlns:svg="http://www.w3.org/2000/svg" version="2.0">
  <sheet id="legacy-sheet" theme="legacy-theme"><title>旧版工作表</title>
    <topic id="legacy-root" timestamp="1010" structure-class="org.xmind.ui.logic.right"><title>旧版根主题</title>
      <children><topics type="attached">
        <topic id="legacy-child" style-id="style-1" xlink:href="xap:attachments/fixture.txt">
          <title>旧版子主题</title><notes><plain>旧版备注</plain><html><p>旧版富文本</p></html></notes>
          <labels><label>测试标签</label></labels>
        </topic>
      </topics></children>
    </topic>
  </sheet>
</xmap-content>"""
write_archive("legacy-original.xmind", {
    "content.xml": legacy,
    "styles.xml": """<?xml version="1.0" encoding="UTF-8"?><xmap-styles xmlns="urn:xmind:xmap:xmlns:style:2.0" version="2.0"/>""",
    "META-INF/manifest.xml": """<?xml version="1.0" encoding="UTF-8"?><manifest xmlns="urn:xmind:xmap:xmlns:manifest:1.0"><file-entry full-path="content.xml" media-type="text/xml"/><file-entry full-path="styles.xml" media-type="text/xml"/><file-entry full-path="attachments/fixture.txt" media-type="text/plain"/></manifest>""",
    "attachments/fixture.txt": b"unchanged attachment",
})

large_branches = []
for branch in range(20):
    sections = []
    for group in range(10):
        sections.append(topic(f"group-{branch}-{group}", f"第 {group + 1} 组", children={
            "attached": [topic(f"small-{branch}-{group}-{leaf}", f"主题 {branch + 1}.{group + 1}.{leaf + 1}") for leaf in range(14)]
        }))
    large_branches.append(topic(f"branch-{branch}", f"第 {branch + 1} 分支", children={"attached": sections}))
write_archive("large-3021.xmind", {
    "content.json": [sheet("large", "大型导图", topic("large-root", "大型导图", children={"attached": large_branches}))],
    "metadata.json": {"dataStructureVersion": "2"},
    "manifest.json": {"file-entries": {"content.json": {}, "metadata.json": {}}},
})
