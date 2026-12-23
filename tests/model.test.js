const test = require("node:test")
const assert = require("node:assert")
const M = require("../Model.js")

const id = (n) => n.toString(16).padStart(12, "0")
const line = (n, state, name, project = "", status = "Up", ports = "") => [id(n), state, status, name, project, ports].join("\t")
const memo = () => ({ order: [], expanded: {} })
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

test("projects are grouped, faults first, stopped projects folded", () => {
  const items = M.layout(M.parse(out).rows, memo())
  assert.deepStrictEqual(items.map((x) => x.name), ["shop", "db", "web", "lone", "nap", "old"])
  assert.strictEqual(items.at(-1).expanded, false)
})

test("order and folding stay put while open", () => {
  const m = memo()
  M.layout(M.parse(out).rows, m)
  const stopped = out.replace(/running/g, "exited")
  const items = M.layout(M.parse(stopped).rows, m)
  assert.deepStrictEqual(items.map((x) => x.name), ["shop", "db", "web", "lone", "nap", "old"])
})

test("commands and confirmation", () => {
  const [group, db] = M.layout(M.parse(out).rows, memo())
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
