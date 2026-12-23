// Parses `docker ps` output and lays it out for the popup. Everything in it is untrusted:
// it is bounded here, drawn only as plain text, and only hex ids and well-formed Compose
// project names are ever passed back to docker.
var MAX_ROWS = 100
var MAX_TEXT = 120
var PROJECT = /^[a-z0-9][a-z0-9_-]{0,62}$/

function clip(value) {
  return String(value || "").replace(/[\u0000-\u001f\u007f]/g, " ").slice(0, MAX_TEXT)
}

function kindOf(state, status) {
  if (state === "restarting" || state === "dead") return "unhealthy"
  if (state !== "running") return "stopped"
  return status.indexOf("(unhealthy)") >= 0 ? "unhealthy" : "running"
}

// The first published TCP port as { port, address }. A wildcard binding is reached over
// loopback; a specific one only at its own address. Both are "" when nothing is published.
function published(ports) {
  var m = /(?:^|, )(\d{1,3}(?:\.\d{1,3}){3}|\[[0-9a-fA-F:]+\]|::):(\d{1,5})(?:-\d+)?->[\d-]+\/tcp/.exec(String(ports || ""))
  if (!m) return { port: "", address: "" }
  var host = m[1] === "0.0.0.0" ? "127.0.0.1" : m[1] === "::" || m[1] === "[::]" ? "[::1]" : m[1]
  if (host.indexOf(":") >= 0 && host.charAt(0) !== "[") host = "[" + host + "]"
  return { port: m[2], address: host + ":" + m[2] }
}

// Lines are "id\tstate\tstatus\tname\tproject\tports". Counts cover every container; only rows are capped.
function parse(text) {
  var rows = []
  var running = 0, unhealthy = 0
  var lines = String(text || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var p = lines[i].split("\t")
    if (p.length < 4 || !/^[0-9a-f]{12,64}$/.test(p[0])) continue
    var kind = kindOf(p[1], p[2])
    if (p[1] === "running") running++
    if (kind === "unhealthy") unhealthy++
    rows.push({ type: "row", id: p[0], state: p[1], status: clip(p[2]), name: clip(p[3]),
                project: PROJECT.test(p[4] || "") ? p[4] : "", port: published(p[5]).port, address: published(p[5]).address, kind: kind,
                on: p[1] === "running" || p[1] === "restarting" })
  }
  return { running: running, unhealthy: unhealthy, total: rows.length, rows: rows.slice(0, MAX_ROWS) }
}

// Turns rows into list items: a header per Compose project followed by its containers, and lone
// containers on their own. Unhealthy comes first, then running, then the rest, by name.
// `memo` ({ order: [], expanded: {} }) keeps order and folding still while the popup is open,
// so nothing jumps away when it is switched. Pass a fresh one each time the popup opens.
function layout(rows, memo) {
  var units = {}, keys = []
  for (var i = 0; i < rows.length; i++) {
    var r = rows[i]
    var key = r.project ? "p:" + r.project : "c:" + r.name
    if (!units[key]) { units[key] = { key: key, project: r.project, name: r.project || r.name, rows: [] }; keys.push(key) }
    units[key].rows.push(r)
  }
  function rank(u) {
    if (u.rows.some(function(r) { return r.kind === "unhealthy" })) return 0
    return u.rows.some(function(r) { return r.on }) ? 1 : 2
  }
  var fresh = keys.filter(function(k) { return memo.order.indexOf(k) < 0 })
  fresh.sort(function(a, b) { return rank(units[a]) - rank(units[b]) || units[a].name.localeCompare(units[b].name) })
  memo.order = memo.order.concat(fresh)

  var items = []
  memo.order.forEach(function(k) {
    var u = units[k]
    if (!u) return
    u.rows.sort(function(a, b) { return a.name.localeCompare(b.name) })
    if (!u.project) { items.push(u.rows[0]); return }
    if (memo.expanded[k] === undefined) memo.expanded[k] = rank(u) < 2
    var on = u.rows.filter(function(r) { return r.on }).length
    items.push({ type: "group", key: k, project: u.project, name: u.project, total: u.rows.length, running: on,
                 unhealthy: u.rows.filter(function(r) { return r.kind === "unhealthy" }).length,
                 on: on > 0, expanded: memo.expanded[k] })
    if (memo.expanded[k]) items = items.concat(u.rows)
  })
  return items
}

// The docker subcommand that flips a switch.
function verbFor(item) {
  if (item.state === "paused") return "unpause"
  return item.on ? "stop" : "start"
}

// The argv for an action. Compose handles a whole project so that depends_on order is kept.
function argvFor(item, verb) {
  if (item.type === "group") return ["timeout", "120", "docker", "compose", "-p", item.project, verb]
  return ["timeout", "60", "docker", verb, item.id]
}

// Whether an action has to be asked for twice.
function needsConfirm(item, verb, guard) {
  if (verb !== "stop" && verb !== "restart") return false
  if (item.type === "group" && item.running > 1) return true
  var g = String(guard || "").toLowerCase()
  return g !== "" && (item.name + " " + (item.project || "")).toLowerCase().indexOf(g) >= 0
}

// The last line docker printed about a failure, bounded.
function reason(stderr) {
  var lines = String(stderr || "").split("\n").map(function(l) { return l.trim() }).filter(Boolean)
  return lines.length ? clip(lines[lines.length - 1]) : ""
}

if (typeof module !== "undefined")
  module.exports = { parse: parse, layout: layout, verbFor: verbFor, argvFor: argvFor, needsConfirm: needsConfirm, reason: reason }
