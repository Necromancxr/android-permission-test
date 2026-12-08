#!/usr/bin/env python3
"""One emulator, one test-owned target, no arbitrary paths, commands or endpoints."""
import io
import json
import re
import subprocess
import threading
import time
import xml.etree.ElementTree as ET
from http.client import HTTPResponse

ADB = ["/opt/android/platform-tools/adb", "-s", "emulator-5554"]
APP = "com.droidbridge.standalone"
FIX = "org.example.offlinecounter"
SETTINGS = "com.android.settings"
SERVICE = APP + "/.execution.android.DroidBridgeAccessibilityService"
stage = "grant"


def require(value):
    if not value:
        raise ValueError("Check failed")


def adb(*args, data=None, timeout=20):
    return subprocess.run(ADB + list(args), input=data, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, timeout=timeout, check=True).stdout


def shell(*args):
    return adb("shell", *args).decode().strip()


def ui():
    path = "/data/local/tmp/test-window.xml"
    shell("rm", "-f", path)
    shell("uiautomator", "dump", path)
    try:
        return list(ET.fromstring(adb("exec-out", "cat", path)).iter("node"))
    finally:
        shell("rm", "-f", path)


def nodes_for(nodes, package, *labels):
    # Compose can merge a title and its explanatory text into one accessible label.
    if package != APP:
        return [n for n in nodes if n.get("package") == package and any(
            n.get(key) in labels for key in ("resource-id", "text", "content-desc"))]
    return [n for n in nodes if n.get("package") == package and
            (n.get("resource-id") in labels or any(line.strip() in labels
             for key in ("text", "content-desc") for line in n.get(key, "").splitlines()))]


def tap_node(node):
    x, y, right, bottom = map(int, re.findall(r"\d+", node.attrib["bounds"]))
    require(right > x and bottom > y and node.get("enabled") == "true")
    shell("input", "tap", str((x + right) // 2), str((y + bottom) // 2))
    time.sleep(0.6)


def bounds(node):
    match = re.fullmatch(r"\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]", node.get("bounds", ""))
    require(match)
    return tuple(map(int, match.groups()))


def local_enable_switch(screen, label):
    # Find the smallest app-owned row that includes the label and its trailing
    # two-state control. Compose may export a semantic switch as a generic View.
    left, top, right, bottom = bounds(label)
    parents = {child: parent for parent in screen for child in parent}
    row = label
    while row is not None and row.get("package") == APP:
        kids = list(row.iter("node"))
        words = {line.strip() for item in kids for key in ("text", "content-desc")
                 for line in item.get(key, "").splitlines() if line.strip()}
        switches = [item for item in kids if item.get("checkable") == "true"]
        if words != {"Enable"} or len(switches) > 1:
            break
        if switches:
            candidate = switches[0]
            x, y, x2, y2 = bounds(candidate)
            row_x, row_y, end_x, end_y = bounds(row)
            require(all(item.get("package") == APP for item in kids))
            require(candidate.get("resource-id") in (None, "", "mcp:enable"))
            require(candidate.get("class") in ("android.view.View", "android.widget.Switch",
                                               "android.widget.CompoundButton"))
            require(candidate.get("clickable") == "true" and candidate.get("enabled") == "true")
            require(candidate.get("checked") == "false")
            require(row_x <= x < x2 <= end_x and row_y <= y < y2 <= end_y)
            require(y <= (top + bottom) // 2 < y2 and (x+x2) >= (left+right))
            return candidate
        row = parents.get(row)
    raise ValueError("No uniquely labelled switch row")


def describe_row(screen, label):
    # A finite structural diagnostic. Never print text, IDs, bounds or tokens.
    _, top, right, bottom = bounds(label)
    parents = {child: parent for parent in screen for child in parent}
    for n in screen:
        if n.get("package") != APP:
            continue
        x, y, _, y2 = bounds(n)
        if not (y <= (top + bottom)//2 < y2):
            continue
        role = {"android.view.View":"view", "android.widget.Switch":"switch",
                "android.widget.CompoundButton":"compound"}.get(n.get("class"), "other")
        bits = "".join("1" if n.get(k) == "true" else "0" for k in
                       ("checkable", "checked", "clickable", "enabled"))
        if n is label:
            relation = "label"
        elif n in label.iter("node"):
            relation = "child"
        elif label in n.iter("node"):
            relation = "parent"
        elif parents.get(n) is parents.get(label):
            relation = "sibling"
        else:
            relation = "peer"
        pos = "right" if x >= right else "overlap"
        print(f"Local row shape {role} {bits} {relation} {pos}", flush=True)


def choose(package, *labels):
    for attempt in range(5):
        screen = ui()
        nodes = nodes_for(screen, package, *labels)
        if nodes:
            require(len(nodes) == 1)
            tap_node(nodes[0])
            return
        if attempt >= 1 and package == APP and any(n.get("package") == APP and n.get("scrollable") == "true" for n in screen):
            shell("input", "swipe", "360", "930", "360", "400", "300")
    raise ValueError("Expected control missing")


def select_local_setup():
    global stage
    stage = "welcome"
    screen = ui()
    if nodes_for(screen, APP, "Start setup", "welcome:start_setup"):
        choose(APP, "Start setup", "welcome:start_setup")
    stage = "local choice"
    require(nodes_for(ui(), APP, "Permissions and connection", "route:SetupChoice"))
    # Choose the agent before selecting the device route: saving the first route
    # may immediately resume Android's guide on the capabilities page.
    choose(APP, "Local MCP")
    stage = "device choice"
    screen = ui()
    if not nodes_for(screen, APP, "Accessibility only"):
        require(any(n.get("package") == APP and n.get("scrollable") == "true" for n in screen))
        shell("input", "swipe", "360", "410", "360", "940", "300")
    choose(APP, "Accessibility only")
    stage = "choice next"
    screen = ui()
    if nodes_for(screen, APP, "Permissions and connection", "route:SetupChoice"):
        choose(APP, "Next", "setup_choice:continue")
    stage = "runtime ready"
    for _ in range(5):
        screen = ui()
        require(nodes_for(screen, APP, "Execution & access", "route:Capabilities"))
        controls = nodes_for(screen, APP, "Continue")
        if len(controls) == 1 and controls[0].get("enabled") == "true":
            tap_node(controls[0])
            return
        require(len(controls) <= 1)
        time.sleep(0.5)
    raise ValueError("Expected ready capabilities page")


def enable_local():
    global stage
    expected = "http://127.0.0.1:8765/mcp"
    def field_values(row):
        return [line.strip() for n in row.iter("node") if n.get("package") == APP
                for line in n.get("text", "").splitlines() if line.strip()]
    # The local settings model loads asynchronously. Merely displaying a page
    # title is insufficient. Never tap while waiting for its data.
    for _ in range(4):
        stage = "local title"
        screen = ui()
        if not nodes_for(screen, APP, "Local MCP", "route:MCP"):
            time.sleep(0.5)
            continue
        stage = "endpoint field"
        tagged = [n for n in screen if n.get("package") == APP and n.get("resource-id") == "mcp:endpoint"]
        if tagged:
            require(len(tagged) == 1 and sorted(field_values(tagged[0])) == ["Endpoint", expected])
            break
        fields = [n for n in screen if n.get("package") == APP and sorted(field_values(n)) == ["Endpoint", expected]]
        exact = [n for n in fields if not any(c in fields for c in list(n))]
        if exact:
            require(len(exact) == 1)
            break
        time.sleep(0.5)
    else:
        raise ValueError("Local page or exact endpoint field missing")
    stage = "enable label"
    labels = nodes_for(screen, APP, "Enable")
    require(len(labels) == 1)
    stage = "enable row"
    describe_row(screen, labels[0])
    tap_node(local_enable_switch(screen, labels[0]))
    stage = "notification decision"


def grant_service():
    global stage
    shell("am", "start", "-W", "-a", "android.settings.ACCESSIBILITY_SETTINGS")
    choose(SETTINGS, "DroidBridge")
    stage = "service switch"
    screen = ui()
    require(nodes_for(screen, SETTINGS, "DroidBridge", "Use DroidBridge"))
    switches = [n for n in screen if n.get("package") == SETTINGS and
                n.get("class") == "android.widget.Switch" and n.get("checked") == "false"]
    intended = [n for n in switches if "use droidbridge" in
                (n.get("text", "") + " " + n.get("content-desc", "")).casefold()]
    if not intended:
        intended = [n for n in screen if n.get("package") == SETTINGS and
                    n.get("text") == "Use DroidBridge" and n.get("enabled") == "true"]
    require(len(intended) == 1)
    tap_node(intended[0])
    stage = "named consent"
    dialog = ui()
    titles = [n for n in dialog if n.get("package") == SETTINGS and
              re.fullmatch(r"Allow DroidBridge to have full control of your device\?",
                           re.sub(r"[\u200e\u200f\u202a-\u202e\u2066-\u2069]", "", n.get("text", "")).strip(), flags=re.I)]
    allow = [n for n in dialog if n.get("package") == SETTINGS and n.get("clickable") == "true"
             and n.get("text", "").casefold() == "allow"]
    require(len(titles) == 1 and len(allow) == 1)
    tap_node(allow[0])
    require(service_enabled())


def row_words(row):
    return {line.strip() for node in row.iter("node") for key in ("text", "content-desc")
            for line in node.get(key, "").splitlines() if line.strip()}


def row_matches(row, title, subtitle):
    # Compose and XML readers can expose the same two labels in one attribute.
    allowed = {title, subtitle, *(title + sep + subtitle for sep in (" ", ", ", "; "))}
    words = row_words(row)
    return (all(n.get("package") == APP for n in row.iter("node")) and words <= allowed
            and ({title, subtitle} <= words or bool(words & (allowed - {title, subtitle}))))


def open_connections():
    # Home and the destination both say "Agent connection". Only hit the
    # actual Home action with its local-only summary, safely inside the viewport.
    for _ in range(5):
        screen = ui()
        require(nodes_for(screen, APP, "DroidBridge status", "route:Home") or
                nodes_for(screen, APP, "Home", "nav:home"))
        rows = [n for n in screen if n.get("package") == APP and n.get("clickable") == "true"
                and n.get("enabled") == "true" and any(row_matches(n, "Agent connection", status)
                    for status in ("Local MCP connected", "Not connected"))]
        require(len(rows) <= 1)
        if rows:
            x, y, right, bottom = bounds(rows[0])
            if 90 <= y < bottom <= 1080 and bottom - y >= 72 and 0 <= x < right <= 720:
                print("Home connection row ready", flush=True)
                tap_node(rows[0])
                return
        print("Home connection row " + ("clipped" if rows else "absent"), flush=True)
        require(any(n.get("package") == APP and n.get("scrollable") == "true" for n in screen))
        start, end = ("490", "850") if rows and y < 90 else ("850", "490")
        shell("input", "swipe", "360", start, "360", end, "300")
    raise ValueError("Home connection action unavailable")


def tunnel_off():
    global stage
    for _ in range(4):
        screen = ui()
        stage = "tunnel page"
        if not nodes_for(screen, APP, "Agent connection", "route:AgentConnections"):
            time.sleep(0.5)
            continue
        stage = "tunnel row"
        chat = nodes_for(screen, APP, "ChatGPT connection", "agent:chatgpt",
                         "ChatGPT connection, Not configured", "ChatGPT connection Not configured",
                         "ChatGPT connection; Not configured")
        local = nodes_for(screen, APP, "Local MCP", "agent:local_mcp",
                          "Local MCP Running", "Local MCP, Running", "Local MCP; Running")
        absent = nodes_for(screen, APP, "Not configured")
        shape = tuple(min(len(items), 2) for items in (chat, local, absent))
        print("Connection page labels %d %d %d" % shape, flush=True)
        if chat and local:
            # Compose may attach the click action to a wrapper. Bind the status to
            # the whole ChatGPT row, never to its peer or to an isolated subtitle.
            parents = {child: parent for parent in screen for child in parent}
            # A tagged parent and its visible text child can denote one row.
            tips = [n for n in chat if not any(k in chat for k in list(n.iter("node"))[1:])]
            if len(tips) != 1:
                continue
            row = tips[0]
            while row is not None and row.get("package") == APP:
                children = list(row.iter("node"))
                if any(node in children for node in local):
                    break
                owner = parents.get(row)
                if (owner is not None and any(peer in owner.iter("node") for peer in local)
                        and all(n in children for n in chat)
                        and row_matches(row, "ChatGPT connection", "Not configured")):
                    stage = "tunnel status"
                    return
                row = owner
        time.sleep(0.5)
    raise ValueError("No positive tunnel-off observation")


def read_http(wire):
    # Bound the raw bytes before parsing HTTP, including headers and chunk framing.
    process = subprocess.Popen(ADB + ["shell", "-T", "toybox", "nc", "-w", "7", "127.0.0.1", "8765"],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    timer = threading.Timer(14, process.kill)
    timer.start()
    try:
        process.stdin.write(wire)
        process.stdin.close()
        raw = process.stdout.read(524289)
        require(len(raw) <= 524288)
        require(process.wait(timeout=2) == 0)
        return raw
    finally:
        timer.cancel()
        if process.poll() is None:
            process.kill()
        process.wait()
        process.stdout.close()


def service_enabled():
    enabled = shell("settings", "get", "secure", "enabled_accessibility_services").split(":")
    return SERVICE in enabled or SERVICE.replace("/.", "/" + APP + ".") in enabled


def local_listener():
    # These tables describe the Android guest, not the host or forwarding process.
    rows = []
    for table in ("tcp", "tcp6"):
        for entry in shell("cat", "/proc/net/" + table).splitlines()[1:]:
            fields = entry.split()
            if fields[3] == "0A" and fields[1].endswith(":223D"):
                rows.append(fields[1])
    require(rows and all(a in ("0100007F:223D",
                               "00000000000000000000000001000000:223D",
                               "0000000000000000FFFF00000100007F:223D") for a in rows))


class ResponseBytes:
    def __init__(self, data):
        self.data = data

    def makefile(self, *args):
        return io.BytesIO(self.data)


def rpc(tool, action, arguments, token=None):
    protocol = "2026-07-28"
    data = json.dumps({"jsonrpc":"2.0", "method":"tools/call", "id":1,
                       "params":{"name":tool, "arguments":{"action":action,"input":arguments},
                                 "_meta":{"io.modelcontextprotocol/protocolVersion":protocol,
                                          "io.modelcontextprotocol/clientCapabilities":{}}}}).encode()
    headers = ["POST /mcp HTTP/1.1", "Host: 127.0.0.1:8765", "Connection: close",
               "Content-Type: application/json", "Accept: application/json, text/event-stream",
               "Mcp-Method: tools/call", "Mcp-Name: " + tool, "MCP-Protocol-Version: " + protocol,
               "Content-Length: " + str(len(data))]
    if token:
        headers.append("Authorization: Bearer " + token)
    wire = ("\r\n".join(headers) + "\r\n\r\n").encode() + data
    raw = read_http(wire)
    response = HTTPResponse(ResponseBytes(raw))
    response.begin()
    if not token:
        require(response.status in (401, 403))
        return
    require(response.status == 200)
    answer = response.read(524289)
    require(len(answer) <= 524288)
    if response.getheader("Content-Type", "").startswith("text/event-stream"):
        answer = next(line[5:].strip() for line in answer.splitlines() if line.startswith(b"data:"))
    result = json.loads(answer)["result"]
    body = result.get("structuredContent")
    if body is None:
        body = json.loads(next(c["text"] for c in result["content"] if c["type"] == "text"))
    return bool(result.get("isError")), body


def trial():
    global stage
    require(not service_enabled())
    require("Success" in adb("install", "--no-streaming", "/counter.apk").decode().splitlines())
    # Grant solely through visible Android settings. A restricted-settings refusal ends the test.
    grant_service()
    print("Android granted Accessibility through its visible settings.", flush=True)

    stage = "setup"
    shell("am", "start", "-W", "-n", APP + "/.MainActivity")
    select_local_setup()
    stage = "local switch"
    enable_local()
    nodes = ui()
    for package in ("com.android.permissioncontroller", "com.google.android.permissioncontroller"):
        deny = nodes_for(nodes, package, "Don't allow", "Don’t allow", "com.android.permissioncontroller:id/permission_deny_button")
        if deny:
            tap_node(deny[0])
            break
    stage = "token"
    choose(APP, "Reveal", "mcp:reveal")
    tokens = [n.get("text") for n in ui() if n.get("package") == APP and
              re.fullmatch(r"[a-zA-Z0-9_-]{43}", n.get("text", ""))]
    require(len(tokens) == 1)
    token = tokens[0]
    stage = "finish setup"
    choose(APP, "Finish setup", "mcp:finish_setup")
    stage = "open connections"
    open_connections()
    tunnel_off()
    stage = "binding"
    local_listener()
    stage = "authentication"
    rpc("context", "status", {})
    require(not rpc("context", "status", {}, token)[0])
    print("Guest-local listener confirmed; tunnel shown unconfigured; unauthenticated request denied.", flush=True)
    stage = "observe"
    shell("am", "start", "-W", "-n", FIX + "/.Counter")
    pid = shell("pidof", APP)
    require(pid.isdigit())
    def count():
        return shell("run-as", FIX, "cat", "files/count")
    require(count() == "0")
    err, scene = rpc("visual", "observe", {"include_image":False,"include_nodes":True}, token)
    require(not err)
    nodes = [n for n in scene["nodes"] if n.get("package_name") == FIX and
             n.get("text","").casefold() == "increment test counter"]
    require(len(nodes) == 1)
    bounds = nodes[0]["bounds"]
    args = {"operation":"tap", "target":"coordinate", "observation_id":scene["observation_id"],
            "x":(bounds["left"]+bounds["right"])//2,"y":(bounds["top"]+bounds["bottom"])//2}
    stage = "tap"
    require(not rpc("visual", "interact", args, token)[0])
    for _ in range(10):
        if count() == "1":
            break
        time.sleep(0.2)
    require(count() == "1")
    print("Authenticated DroidBridge tap changed fixture counter from zero to one.", flush=True)
    stage = "revoke"
    # Remove exactly the previously granted service. Never edit another user's settings.
    current = shell("settings", "get", "secure", "enabled_accessibility_services")
    require(current in (SERVICE, SERVICE.replace("/.", "/" + APP + ".")))
    shell("settings", "delete", "secure", "enabled_accessibility_services")
    time.sleep(2)
    require(not service_enabled() and pid == shell("pidof", APP))
    stage = "denial"
    require(not rpc("context", "status", {}, token)[0])
    err, refused = rpc("visual", "interact", args, token)
    require(err and refused.get("code") in ("CAPABILITY_UNAVAILABLE", "PERMISSION_DENIED", "PERMISSION_REQUIRED"))
    evidence = json.dumps({k:refused[k] for k in ("message","capability","permission","reason","details") if k in refused})
    require(re.search(r"\b(accessibility([ _.-]service)?|bind_accessibility_service)\b", evidence, re.I))
    time.sleep(1)
    require(count() == "1" and pid == shell("pidof", APP))
    print("Accessibility revoked: same request explicitly refused, same live process, counter still one.", flush=True)
    stage = "cleanup"
    require("Success" in adb("uninstall", FIX).decode().splitlines())


if __name__ == "__main__":
    try:
        trial()
    except Exception:
        print("Test stopped at " + stage, flush=True)
        raise SystemExit(1)
