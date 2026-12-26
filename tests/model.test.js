const test = require("node:test")
const assert = require("node:assert")
const M = require("../Model.js")

const id = (n) => n.toString(16).padStart(12, "0")
const line = (n, state, name, project = "", status = "Up", ports = "") => [id(n), state, status, name, project, ports].join("\t")
const memo = () => M.memory()
const names = (items) => items.filter((x) => x.type !== "section").map((x) => x.bucket ? "[stopped]" : x.name)
const out = [
  line(1, "exited", "old-db", "old", "Exited (0)"),
  line(2, "running", "web", "shop", "Up (healthy)", "0.0.0.0:8080->80/tcp, [::]:8080->80/tcp"),
  line(3, "running", "db", "shop", "Up (unhealthy)"),
  line(4, "running", "lone"),
  line(5, "paused", "nap"),
].join("\n")

test("counts, ports and switch verbs", () => {
  const r = M.parse(out)
  assert.deepStrictEqual([r.running, r.unhealthy, r.total], [3, 1, 5])
  assert.deepStrictEqual(r.rows.map((x) => x.port), ["", "8080", "", "", ""])
  assert.deepStrictEqual(r.rows.map(M.verbFor), ["start", "stop", "stop", "stop", "unpause"])
})

test("faults lead, projects follow", () => {
  const items = M.layout(M.parse(out).rows, memo())
  assert.deepStrictEqual(names(items), ["db", "old", "shop", "web", "lone", "nap"])
  // One surface each: the faults, every project with its containers, the lone containers.
  assert.deepStrictEqual(items.map((x) => (x.first ? "[" : "") + x.name + (x.last ? "]" : "")), ["[db]", "[old]", "[shop", "web]", "[lone", "nap]"])
  const shop = items.find((x) => x.name === "shop")
  assert.deepStrictEqual([shop.running, shop.total, shop.unhealthy], [2, 2, 1])
  assert.strictEqual(items.find((x) => x.name === "old").expanded, false)
})

test("two or more stopped things fold into one row", () => {
  const rows = M.parse([line(1, "running", "up"), line(2, "exited", "a", "", "Exited (0) 2 days ago"),
    line(3, "exited", "b", "old", "Exited (137) 2 days ago")].join("\n")).rows
  const m = memo()
  const items = M.layout(rows, m)
  assert.deepStrictEqual(names(items), ["up", "[stopped]"])
  assert.strictEqual(items.at(-1).total, 2)
  m.expanded.stopped = true
  assert.deepStrictEqual(names(M.layout(rows, m)), ["up", "[stopped]", "a", "old"])
})

test("a container that fell over needs attention, one that was stopped does not", () => {
  const row = (status) => M.parse(line(1, "exited", "x", "", status)).rows[0]
  assert.ok(M.crashed(row("Exited (1) 4 minutes ago")))
  for (const c of [0, 130, 137, 143]) assert.ok(!M.crashed(row(`Exited (${c}) 1 hour ago`)))
})

test("order and placement stay put while open", () => {
  const m = memo()
  const before = names(M.layout(M.parse(out).rows, m))
  const after = M.layout(M.parse(out.replace(/running/g, "exited")).rows, m)
  assert.deepStrictEqual(names(after), before)
})

test("a status fits on one line", () => {
  const cases = { "Up 2 hours (healthy)": "Up 2h", "Up About a minute": "Up 1m", "Up Less than a second": "Up 1s",
    "Exited (0) 2 days ago": "Exited (0) 2d ago", "Up 3 weeks (Paused)": "Up 3w (Paused)", "Up 5 seconds (health: starting)": "Up 5s (health: starting)", "": "" }
  for (const [long, short] of Object.entries(cases)) assert.strictEqual(M.short(long), short)
})

test("the keyboard walks the rows and stops at the ends", () => {
  const items = M.layout(M.parse(out).rows, memo())
  const first = M.step(items, -1, 1)
  assert.strictEqual(items[first].name, "db")
  assert.strictEqual(items[M.step(items, first, 1)].name, "old")
  assert.strictEqual(M.step(items, first, -1), first)
  assert.strictEqual(M.step(items, items.length - 1, 1), items.length - 1)
  assert.strictEqual(M.step([], -1, 1), -1)
})

test("commands and confirmation", () => {
  const items = M.layout(M.parse(out).rows, memo())
  const group = items.find((x) => x.name === "shop"), db = items.find((x) => x.name === "db")
  assert.deepStrictEqual(M.argvFor(group, "stop"), ["timeout", "120", "docker", "compose", "-p", "shop", "stop"])
  assert.deepStrictEqual(M.argvFor(db, "restart"), ["timeout", "60", "docker", "restart", id(3)])
  assert.ok(M.needsConfirm(group, "stop", ""))
  assert.ok(!M.needsConfirm(group, "start", "shop"))
  assert.ok(M.needsConfirm(db, "stop", "SHOP"))
  assert.ok(!M.needsConfirm(db, "stop", "prod"))
})

test("untrusted values are refused or bounded", () => {
  assert.strictEqual(M.parse("Cannot connect to the Docker daemon").total, 0)
  assert.strictEqual(M.parse("--help\trunning\tUp\tx\t\t").total, 0)
  assert.strictEqual(M.parse(line(1, "running", "x", "--file=/etc/x")).rows[0].project, "")
  const img = '<img src="https://example.com/x">'
  assert.strictEqual(M.parse(line(1, "running", img)).rows[0].name, img)
  assert.strictEqual(M.reason("a\n" + "e".repeat(500) + "\n").length, 120)
  assert.strictEqual(M.parse(Array.from({ length: 150 }, (_, i) => line(i, "running", `c${i}`)).join("\n")).rows.length, 100)
})

test("the copied address follows the binding", () => {
  const at = (ports) => M.parse(line(1, "running", "x", "", "Up", ports)).rows[0].address
  assert.strictEqual(at("0.0.0.0:8080->80/tcp, [::]:8080->80/tcp"), "127.0.0.1:8080")
  assert.strictEqual(at("192.168.1.5:5432->5432/tcp"), "192.168.1.5:5432")
  assert.strictEqual(at(":::9000->9000/tcp"), "[::1]:9000")
  assert.strictEqual(at("53/udp, 127.0.0.1:53->53/udp"), "")
  assert.strictEqual(at("6379/tcp"), "")
})
