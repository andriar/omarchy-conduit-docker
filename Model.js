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

// Exit codes that mean somebody stopped the container: clean exit, Ctrl+C, and the two signals
// `docker stop` ends with. Anything else is a container that fell over.
var STOPPED_CODES = [0, 130, 137, 143]

function crashed(row) {
  var m = /^Exited \((\d+)\)/.exec(row.status)
  return row.state === "exited" && m !== null && STOPPED_CODES.indexOf(Number(m[1])) < 0
}

// Docker's status, short enough for one line: "Up 2 hours (healthy)" is "Up 2h".
var UNITS = { second: "s", minute: "m", hour: "h", day: "d", week: "w", month: "mo", year: "y" }
function short(status) {
  return String(status || "").replace(/ ?\(healthy\)/, "")
    .replace(/\bLess than a second\b/i, "1s")
    .replace(/\b(?:About )?(an?|\d+) (second|minute|hour|day|week|month|year)s?\b/gi, function(all, n, unit) {
      return (/^an?$/i.test(n) ? "1" : n) + UNITS[unit.toLowerCase()]
    })
}

function needsAttention(row) {
  return row.kind === "unhealthy" || crashed(row)
}

// A fresh layout memory. It keeps order, placement and folding still while the popup is open,
// so nothing jumps away when it is switched. Pass a new one each time the popup opens.
function memory() {
  return { order: [], expanded: {}, attention: {}, stopped: {}, bucket: false }
}

// Turns rows into list items: what needs attention, then a header per Compose project followed by
// its containers, then lone containers, then everything stopped folded under one header. Items with the
// same `block` share one surface; `first` and `last` mark its ends.
function layout(rows, memo) {
  var attention = [], units = {}, keys = []
  rows.forEach(function(r) {
    if (memo.attention[r.id] === undefined) memo.attention[r.id] = needsAttention(r)
    var key = r.project ? "p:" + r.project : "c:" + r.name
    if (!units[key]) { units[key] = { key: key, project: r.project, name: r.project || r.name, all: [], rows: [] }; keys.push(key) }
    units[key].all.push(r)
    r.depth = 0
    r.attention = memo.attention[r.id]
    if (r.attention) attention.push(r)
    else units[key].rows.push(r)
  })
  function byName(a, b) { return a.name.localeCompare(b.name) }
  attention.sort(byName)

  // A lone container that needs attention is listed there and nowhere else.
  keys = keys.filter(function(k) { return units[k].project || units[k].rows.length })
  var fresh = keys.filter(function(k) { return memo.order.indexOf(k) < 0 })
  fresh.forEach(function(k) {
    var u = units[k]
    memo.stopped[k] = u.rows.length > 0 && !u.all.some(function(r) { return r.on || r.state === "paused" || memo.attention[r.id] })
  })
  fresh.sort(function(a, b) { return byName(units[a], units[b]) })
  memo.order = memo.order.concat(fresh)
  var shown = memo.order.filter(function(k) { return keys.indexOf(k) >= 0 })
  var stopped = shown.filter(function(k) { return memo.stopped[k] })
  // One stopped thing is not worth folding away.
  if (stopped.length > 1) memo.bucket = true
  var active = memo.bucket ? shown.filter(function(k) { return !memo.stopped[k] }) : shown

  var items = []
  function add(k, depth, block) {
    var from = items.length
    place(k, depth)
    for (var i = from; i < items.length; i++) items[i].block = block
  }
  function place(k, depth) {
    var u = units[k]
    u.rows.sort(byName)
    if (!u.project) { u.rows[0].depth = depth; items.push(u.rows[0]); return }
    if (memo.expanded[k] === undefined) memo.expanded[k] = !memo.stopped[k]
    var on = u.all.filter(function(r) { return r.on }).length
    items.push({ type: "group", key: k, project: u.project, name: u.project, depth: depth, total: u.all.length, running: on,
                 unhealthy: u.all.filter(function(r) { return r.kind === "unhealthy" }).length,
                 on: on > 0, expanded: memo.expanded[k] })
    if (memo.expanded[k]) u.rows.forEach(function(r) { r.depth = depth + 1; items.push(r) })
  }

  attention.forEach(function(r) { r.block = "attention"; items.push(r) })
  active.forEach(function(k) { if (units[k].project) add(k, 0, k) })
  active.forEach(function(k) { if (!units[k].project) add(k, 0, "lone") })
  if (memo.bucket && stopped.length) {
    if (memo.expanded.stopped === undefined) memo.expanded.stopped = false
    var total = stopped.reduce(function(n, k) { return n + units[k].all.length }, 0)
    items.push({ type: "group", bucket: true, key: "stopped", project: "", name: "", depth: 0, total: total, running: 0,
                 unhealthy: 0, on: false, block: "stopped", expanded: memo.expanded.stopped })
    if (memo.expanded.stopped) stopped.forEach(function(k) { add(k, 1, "stopped") })
  }
  items.forEach(function(it, i) {
    it.first = i === 0 || items[i - 1].block !== it.block
    it.last = i === items.length - 1 || items[i + 1].block !== it.block
  })
  return items
}

// The row `dy` further down from `from` (-1: not on the list yet).
function step(items, from, dy) {
  if (!items.length) return -1
  return from < 0 ? 0 : Math.max(0, Math.min(items.length - 1, from + dy))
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
  module.exports = { parse: parse, layout: layout, memory: memory, step: step, crashed: crashed, short: short, verbFor: verbFor, argvFor: argvFor, needsConfirm: needsConfirm, reason: reason }
