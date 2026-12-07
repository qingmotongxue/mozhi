import base64
import json
import os
from pathlib import Path
import select
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import zipfile
from contextlib import contextmanager


class MCPClient:
    def __init__(self, path, environment, *, modern=False):
        self.process = subprocess.Popen(
            [path, "--mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=environment
        )
        self.next_id = 0
        self.modern = modern

    def call(self, method, params=None):
        self.next_id += 1
        params = dict(params or {})
        if self.modern:
            params["_meta"] = {"io.modelcontextprotocol/protocolVersion": "2026-07-28",
                               "io.modelcontextprotocol/clientCapabilities": {}}
        request = {"jsonrpc": "2.0", "id": self.next_id, "method": method, "params": params}
        self.process.stdin.write((json.dumps(request) + "\n").encode())
        self.process.stdin.flush()
        assert select.select([self.process.stdout], [], [], 29)[0], method
        response = json.loads(self.process.stdout.readline())
        assert response["id"] == self.next_id and "result" in response, response
        return response["result"]

    def tool(self, name, *, fails=False, **arguments):
        result = self.call("tools/call", {"name": "mozhi_" + name, "arguments": arguments})
        assert result.get("isError", False) == fails, result
        return result["content"][0]["text"] if fails else result["structuredContent"]

    def preview(self, *, max_dimension=1200, **arguments):
        result = self.call("tools/call", {"name": "mozhi_preview_map", "arguments": {
            "maxDimension": max_dimension, **arguments,
        }})
        assert not result.get("isError", False), result["content"][0]
        summary = result["structuredContent"]
        text, image = result["content"]
        assert json.loads(text["text"]) == summary
        assert image["type"] == "image" and image["mimeType"] == "image/png"
        png = base64.b64decode(image["data"], validate=True)
        assert png[:16] == b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR"
        width, height = struct.unpack_from(">II", png, 16)
        assert (width, height) == (summary["width"], summary["height"])
        assert 0 < max(width, height) <= max_dimension
        return summary, png

    def close(self):
        self.process.stdin.close()
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()


@contextmanager
def host(path, folder):
    instance = "t" + str(os.getpid())
    environment = dict(os.environ, MOZHI_MCP_TEST_INSTANCE=instance)
    endpoint = Path(tempfile.gettempdir()) / ("mozhi-test-" + instance)
    with (folder / "mcp-host.log").open("wb") as log:
        app = subprocess.Popen([path, "--mcp-app"], env=environment, stdout=log, stderr=log)
        try:
            deadline = time.monotonic() + 5
            while not (endpoint / "s").is_socket():
                assert app.poll() is None and time.monotonic() < deadline, "Native host did not start"
                time.sleep(0.03)
            yield environment
        finally:
            if app.poll() is None:
                app.terminate()
                try:
                    app.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    app.kill()
                    app.wait()
            if endpoint.is_dir():
                shutil.rmtree(endpoint)


def verify_legacy(binary, environment, folder):
    client = MCPClient(binary, environment)
    try:
        ready = client.call("initialize", {
            "protocolVersion": "2025-11-25", "capabilities": {},
            "clientInfo": {"name": "mozhi-verifier", "version": "1"},
        })
        assert ready["protocolVersion"] == "2025-11-25"
        assert ready["serverInfo"]["name"] == "mozhi"
        tools = client.call("tools/list")["tools"]
        assert len(tools) == 9 and client.tool("list_documents")["documents"] == []
        document = client.tool("create_document", title="原生 MCP 联动验收")
        assert document["windowVisible"] is False
        document_id = document["documentId"]
        root = document["sheets"][0]["rootTopicId"]
        updated = client.tool(
            "edit_map", documentId=document_id, expectedRevision=document["revision"],
            operations=[
                {"op": "add_topic", "title": "计划", "ref": "plan"},
                {"op": "add_topic", "title": "复查", "parentId": "$plan", "ref": "review"},
                {"op": "add_topic", "title": "验收", "parentId": "$plan", "ref": "accept"},
                {"op": "update_topic", "topicId": "$review", "notes": "本机直接读写", "labels": ["验证"],
                 "link": "https://example.org/review"},
                {"op": "add_relationship", "fromId": "$review", "toId": "$accept", "title": "完成后"},
                {"op": "add_boundary", "topicIds": ["$review", "$accept"], "title": "质检"},
                {"op": "add_summary", "topicIds": ["$review", "$accept"], "title": "整理", "ref": "summary"},
                {"op": "set_layout", "layout": "timeline"},
            ],
        )
        assert updated["revision"] == document["revision"] + 1
        focus = client.tool("focus_topic", documentId=document_id, topicId=updated["refs"]["review"])
        assert focus["topicId"] == updated["refs"]["review"] and focus["windowVisible"] is False
        active = client.tool("list_documents")["documents"][0]
        assert active["selectedTopicIds"] == [focus["topicId"]] and active["windowVisible"] is False
        summary, light = client.preview(documentId=document_id, theme="light", max_dimension=480)
        dark_summary, dark = client.preview(documentId=document_id, theme="dark", max_dimension=480)
        assert summary == dark_summary and summary["revision"] == updated["revision"]
        assert summary["windowVisible"] is False and light != dark
        (folder / "mcp-canvas-light.png").write_bytes(light)
        (folder / "mcp-canvas-dark.png").write_bytes(dark)
        view = client.tool("read_map", documentId=document_id, depth=5, limit=30)
        assert view["layout"] == "timeline" and view["topics"][0]["topicId"] == root
        assert view["relationships"][0]["title"] == "完成后"
        plan = next(topic for topic in view["topics"] if topic["topicId"] == updated["refs"]["plan"])
        assert plan["boundaries"][0]["title"] == "质检"
        assert plan["summaries"][0]["topicId"] == updated["refs"]["summary"]
        search = client.tool("read_map", documentId=document_id, query="直接读写", limit=1)
        assert search["total"] == 1 and search["topics"][0]["labels"] == ["验证"]
        assert search["topics"][0]["link"] == "https://example.org/review"
        page = client.tool("read_map", documentId=document_id, depth=5, limit=2)
        assert page["nextOffset"] == 2 and page["total"] == view["total"]

        aborted = client.tool("edit_map", fails=True, documentId=document_id, operations=[
            {"op": "update_topic", "topicId": root, "title": "不应写入"},
            {"op": "delete_topic", "topicId": root},
        ])
        assert "第 2 条" in aborted
        after = client.tool("read_map", documentId=document_id, depth=0)
        assert after["revision"] == updated["revision"] and after["topics"][0]["title"] == "原生 MCP 联动验收"
        stale = client.tool("edit_map", fails=True, documentId=document_id, expectedRevision=document["revision"],
                            operations=[{"op": "rename_sheet", "title": "过期变更"}])
        assert "已变更" in stale
        assert "请先保存" in client.tool("close_document", documentId=document_id, fails=True)

        destination = folder / "MCP 验收.xmind"
        if destination.exists():
            destination.unlink()
        saved = client.tool("save_document", documentId=document_id, path=str(destination))
        assert not saved["dirty"] and saved["windowVisible"] is False and destination.is_file()
        with zipfile.ZipFile(destination) as archive:
            assert json.loads(archive.read("content.json"))[0]["rootTopic"]["title"] == "原生 MCP 联动验收"
        reopened = client.tool("open_document", path=str(destination))
        assert reopened["documentId"] == document_id and reopened["windowVisible"] is False
        other = folder / "MCP 旧版验收.xmind"
        shutil.copyfile(folder / "legacy-original.xmind", other)
        legacy = client.tool("open_document", path=str(other))
        assert legacy["documentId"] != document_id and legacy["windowVisible"] is False
        assert "指定文档 ID" in client.tool("read_map", fails=True)
        client.tool("edit_map", documentId=legacy["documentId"], operations=[
            {"op": "update_topic", "topicId": legacy["sheets"][0]["rootTopicId"], "title": "旧版 XMind MCP 验收"},
        ])
        client.tool("save_document", documentId=legacy["documentId"])
        with zipfile.ZipFile(other) as archive:
            assert "旧版 XMind MCP 验收" in archive.read("content.xml").decode()
        before = destination.read_bytes()
        client.tool("save_document", fails=True, documentId=legacy["documentId"], path=str(destination))
        assert destination.read_bytes() == before
        print("PASS: stdio, headless create/open/focus, unsaved PNG in both themes, rollback, search and XMind saves")
    finally:
        client.close()


def verify_modern(binary, environment):
    client = MCPClient(binary, environment, modern=True)
    try:
        discovered = client.call("server/discover")
        assert "2026-07-28" in discovered["supportedVersions"]
        assert discovered["_meta"]["io.modelcontextprotocol/serverInfo"]["name"] == "mozhi"
        listed = client.call("tools/list")
        assert listed["resultType"] == "complete" and listed["ttlMs"] > 0
        documents = client.tool("list_documents")["documents"]
        assert len(documents) == 2 and all(item["windowVisible"] is False for item in documents)
        for document in documents:
            assert client.tool("close_document", documentId=document["documentId"])["closed"] is True
        assert client.tool("list_documents")["documents"] == []
        print("PASS: 2026-07-28 stateless discovery and calls on the same live documents")
    finally:
        client.close()


if __name__ == "__main__":
    binary, folder = map(lambda path: Path(path).resolve(), sys.argv[1:3])
    with host(binary, folder) as environment:
        verify_legacy(binary, environment, folder)
        verify_modern(binary, environment)
