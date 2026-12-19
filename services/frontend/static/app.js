// Same-origin relative URLs: the ALB (or local nginx) routes /api/* to the right service, so no CORS.
"use strict";

const $ = (id) => document.getElementById(id);
const money = (cents) => "$" + (cents / 100).toFixed(2);
const time = (iso) => new Date(iso).toLocaleString([], { dateStyle: "medium", timeStyle: "short" });
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// Build an element. Text is always added as text, never as HTML, so user input can't inject markup.
function el(tag, props = {}, ...children) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(props)) {
    if (key in node) node[key] = value;
    else node.setAttribute(key, value);
  }
  node.append(...children);
  return node;
}

async function api(method, path, body) {
  const resp = await fetch(path, {
    method,
    headers: body ? { "Content-Type": "application/json" } : {},
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = await resp.json().catch(() => null);
  if (resp.status === 401 && user) { sessionEnded(); throw new Error("your session ended"); }
  if (!resp.ok) {
    const reason = (data && (data.details ? data.details.join(", ") : data.error)) || `the server answered ${resp.status}`;
    throw Object.assign(new Error(reason), { status: resp.status });
  }
  return data;
}

// Remembered across page reloads. Private browsing can block storage, so failures are ignored.
const saved = {
  get(key, fallback) { try { return JSON.parse(localStorage.getItem(key)) ?? fallback; } catch { return fallback; } },
  set(key, value) { try { localStorage.setItem(key, JSON.stringify(value)); } catch { /* not saved */ } },
};

/* ---------------------------------------------------------------- login */
// What each role sees. This only decides what is shown: the services check every request themselves.
const TABS = {
  customer: [["shop", "Shop"], ["orders", "My orders"]],
  admin: [["orders", "Orders"], ["stock", "Stock"], ["customers", "Customers"], ["system", "Live system"]],
};
let user = null;  // { id, name, role } once logged in

const MODES = {
  login: { title: "Log in", path: "/api/users/login", id: "Email", button: "Log in", links: [["signup", "Create an account"], ["admin", "Admin login"]] },
  signup: { title: "Create an account", path: "/api/users/signup", id: "Email", button: "Create account", links: [["login", "I already have an account"]] },
  admin: { title: "Admin login", path: "/api/users/admin-login", id: "Username", button: "Log in", links: [["login", "Back to customer login"]] },
};
let mode = "login";

function setMode(name) {
  mode = name;
  const m = MODES[mode];
  $("login-title").textContent = m.title;
  $("login-id-label").textContent = m.id;
  $("login-id").type = mode === "admin" ? "text" : "email";
  $("login-id").autocomplete = mode === "admin" ? "username" : "email";
  $("login-password").autocomplete = mode === "signup" ? "new-password" : "current-password";
  $("login-password").value = "";
  $("name-field").hidden = mode !== "signup";
  $("login-submit").textContent = m.button;
  $("login-msg").textContent = "";
  $("login-links").replaceChildren(...m.links.map(([to, text]) => el("button", {
    type: "button", className: "link", textContent: text, onclick: () => { $("login-id").value = ""; setMode(to); },
  })));
  $(mode === "signup" ? "login-name" : "login-id").focus();
}

$("login-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const id = $("login-id").value;
  const password = $("login-password").value;
  const body = { login: { email: id, password }, admin: { username: id, password }, signup: { name: $("login-name").value, email: id, password } }[mode];
  $("login-submit").disabled = true;
  try {
    await api("POST", MODES[mode].path, body);
    location.replace("/");  // a fresh page, so nothing from an earlier user is left in memory
  } catch (err) {
    $("login-msg").textContent = `${err.message[0].toUpperCase()}${err.message.slice(1)}.`;
    $("login-submit").disabled = false;
  }
});

$("logout").addEventListener("click", async () => {
  try {
    await api("POST", "/api/users/logout");
  } catch (err) {
    $("boot-msg").textContent = `Couldn't log out: ${err.message}. Try again.`;
    return;
  }
  saved.set("cart", {});
  location.replace("/");
});

function sessionEnded() {
  user = null;
  location.replace("/?ended");
}

function showLogin() {
  const pictures = ["backpack", "mug", "headphones", "plant", "lamp", "tshirt", "cap", "keyboard", "mug"];
  $("wall").replaceChildren(...pictures.map((id) => el("img", { src: `/static/img/${id}.svg`, alt: "" })));
  $("login").hidden = false;
  setMode("login");
  if (location.search === "?ended") $("login-msg").textContent = "Your session ended. Log in again.";
}

/* ---------------------------------------------------------------- shop */
const MAX_QUANTITY = 99;
const LOW_STOCK = 5;
let products = [];
let category = "All";
let cart = saved.get("cart", {});  // { productId: quantity }

function renderProducts() {
  const names = ["All", ...new Set(products.map((p) => p.category))];
  $("categories").replaceChildren(...names.map((name) => el("button", {
    type: "button",
    textContent: name,
    "aria-pressed": String(name === category),
    onclick: () => { category = name; renderProducts(); },
  })));

  const shown = products.filter((p) => category === "All" || p.category === category);
  $("products").replaceChildren(...shown.map((p) => el("article", { className: p.stock > 0 ? "product" : "product sold-out" },
    el("img", { src: `/static/img/${encodeURIComponent(p.id)}.svg`, alt: "", width: 200, height: 140 }),
    el("div", { className: "info" },
      el("h2", { textContent: p.name }),
      el("p", { className: "muted", textContent: p.description }),
      el("div", { className: "buy" },
        el("div", {},
          el("div", { className: "price", textContent: money(p.price_cents) }),
          ...(p.stock > 0 && p.stock <= LOW_STOCK ? [el("div", { className: "low", textContent: `Only ${p.stock} left` })] : [])),
        p.stock > 0
          ? el("button", { type: "button", textContent: "Add", "aria-label": `Add ${p.name}`, onclick: () => changeCart(p.id, 1) })
          : el("span", { className: "chip out", textContent: "Sold out" }))))));
}

function changeCart(id, by) {
  const product = products.find((p) => p.id === id);
  const wanted = (cart[id] || 0) + by;
  const quantity = Math.min(wanted, product.stock, MAX_QUANTITY);
  if (quantity > 0) cart[id] = quantity; else delete cart[id];
  saved.set("cart", cart);
  $("cart-msg").textContent = wanted > product.stock ? `There are only ${product.stock} of ${product.name} in stock.` : "";
  renderCart();
}

// Someone else may have bought it since it was put in the cart.
function fitCartToStock() {
  let changed = false;
  for (const p of products) {
    if (!(cart[p.id] > p.stock)) continue;
    changed = true;
    if (p.stock > 0) cart[p.id] = p.stock; else delete cart[p.id];
  }
  if (!changed) return;
  saved.set("cart", cart);
  if (!$("cart-msg").textContent) $("cart-msg").textContent = "Your cart was lowered to what is still in stock.";
}

function renderCart() {
  const lines = products.filter((p) => cart[p.id]);
  $("cart-lines").replaceChildren(...lines.map((p) => el("li", {},
    el("span", { textContent: p.name }),
    el("span", { className: "qty" },
      el("button", { type: "button", textContent: "−", "aria-label": `Remove one ${p.name}`, onclick: () => changeCart(p.id, -1) }),
      el("span", { textContent: cart[p.id] }),
      el("button", { type: "button", textContent: "+", "aria-label": `Add one ${p.name}`, onclick: () => changeCart(p.id, 1) })),
    el("span", { className: "muted", textContent: money(p.price_cents * cart[p.id]) }))));
  $("cart-empty").hidden = lines.length > 0;
  $("cart-total").textContent = money(lines.reduce((sum, p) => sum + p.price_cents * cart[p.id], 0));
}

async function loadProducts() {
  try {
    products = await api("GET", "/api/products");
    fitCartToStock();
    renderProducts();
    renderCart();
  } catch (err) {
    $("products").replaceChildren(el("p", { className: "msg", textContent: `Couldn't load the products: ${err.message}. Reload the page to try again.` }));
  }
}

$("place-order").addEventListener("click", async (event) => {
  const items = products.filter((p) => cart[p.id]).map((p) => ({ product_id: p.id, quantity: cart[p.id] }));
  if (!items.length) { $("cart-msg").textContent = "Add a product first."; return; }

  const button = event.target;
  button.disabled = true;  // one click, one order
  try {
    const order = await api("POST", "/api/orders", { items });
    cart = {};
    saved.set("cart", cart);
    $("cart-msg").textContent = "";
    renderCart();
    selected = order;
    location.hash = "#orders";
  } catch (err) {
    $("cart-msg").textContent = `Couldn't place the order: ${err.message}.`;
    if (err.status === 409) await loadProducts();  // show the stock as it is now
  } finally {
    button.disabled = false;
  }
});

/* ---------------------------------------------------------------- orders */
let orders = [];
let selected = null;  // the order shown in the progress panel

const summary = (order) => order.items.map((i) => `${i.quantity} × ${i.name}`).join(", ");
const copyChip = (by) => el("span", { className: `chip ${by.color}`, textContent: `${by.color} ${by.version}` });

async function loadOrders() {
  try {
    orders = await api("GET", "/api/orders");
    $("orders-msg").textContent = "";
  } catch (err) {
    $("orders-msg").textContent = `Couldn't load the orders: ${err.message}.`;
  }
  if (!selected && orders.length) selectOrder(orders[0]);
  renderOrders();
}

function renderOrders() {
  const admin = user.role === "admin";
  $("orders-sum").textContent = admin && orders.length
    ? `${orders.length} ${orders.length === 1 ? "order" : "orders"}, ${money(orders.reduce((sum, o) => sum + o.total_cents, 0))} in total` : "";
  if (!orders.length) {
    $("order-list").replaceChildren(el("p", { className: "muted", textContent: user.role === "admin" ? "No customer has ordered yet." : "You haven't ordered yet. Place an order from the Shop tab." }));
    return;
  }
  $("order-list").replaceChildren(...orders.map((o) => el("button", {
    type: "button",
    className: "order",
    "aria-pressed": String(Boolean(selected) && selected.id === o.id),
    onclick: () => { selectOrder(o); renderOrders(); },
  },
    el("strong", { textContent: admin ? o.customer : time(o.created_at) }),
    el("strong", { className: "right", textContent: money(o.total_cents) }),
    el("span", { className: "muted", textContent: summary(o) }),
    // Which copy took the order, and when: only the admin needs those.
    ...(admin ? [el("span", { className: "right" }, copyChip(o.served_by)), el("span", { className: "muted", textContent: time(o.created_at) })] : []))));
}

// Follow one order until its receipt exists: orders -> SQS -> Lambda -> S3 -> receipts.
async function selectOrder(order) {
  selected = order;
  const queued = order.receipt_queued !== false;  // only known right after placing the order
  renderTracker(order, null, queued ? "waiting" : "not-sent");
  for (let attempt = 0; queued && attempt < 30; attempt++) {
    try {
      const receipt = await api("GET", `/api/receipts/${order.id}`);
      if (selected === order) renderTracker(order, receipt, "ready");
      return;
    } catch (err) {
      if (err.status !== 404) { if (selected === order) renderTracker(order, null, "error"); return; }
    }
    await sleep(1000);
    if (selected !== order) return;
  }
  if (queued) renderTracker(order, null, "late");
}

function renderTracker(order, receipt, state) {
  const took = receipt && (new Date(receipt.receipt_created_at) - new Date(receipt.ordered_at)) / 1000;
  const steps = [
    ["Order placed", "Saved by the orders service", "done"],
    ["Sent to the queue", "SQS holds it until it's processed", state === "not-sent" ? "" : "done"],
    ["Receipt written", receipt ? `Lambda saved it to S3 ${took < 0.1 ? "in under 0.1 s" : `after ${took.toFixed(1)} s`}` : "Lambda saves it to S3", receipt ? "done" : state === "waiting" ? "now" : ""],
    ["Receipt ready", "Served by the receipts service", receipt ? "done" : ""],
  ];
  const problem = {
    "not-sent": "The order is saved, but it couldn't be sent to the queue, so there won't be a receipt.",
    late: "The receipt is taking longer than usual. Select the order again to check.",
    error: "Couldn't reach the receipts service. Select the order again to retry.",
  }[state];

  $("tracker").replaceChildren(
    el("h2", {}, "Order ", el("span", { className: "mono", textContent: order.id })),
    el("ul", { className: "steps" }, ...steps.map(([name, detail, status]) => el("li", { className: status },
      el("div", { className: "name", textContent: name }),
      el("div", { className: "muted", textContent: detail })))),
    ...(problem ? [el("p", { className: "msg", textContent: problem })] : []),
    ...(receipt ? [el("button", { type: "button", className: "main", textContent: "View receipt", onclick: () => showReceipt(receipt) })] : []));
}

function showReceipt(r) {
  const row = (name, value, cls = "") => [el("dt", { className: cls, textContent: name }), el("dd", { className: cls, textContent: value })];
  $("receipt-body").replaceChildren(
    el("dl", {}, ...row("Order", r.receipt_for_order), ...row("Customer", r.customer), ...row("Date", time(r.ordered_at))),
    el("dl", {}, ...r.items.flatMap((i) => row(`${i.quantity} × ${i.name}`, money(i.price_cents * i.quantity)))),
    el("dl", {}, ...row("Total", money(r.total_cents), "sum")),
    el("dl", {}, ...row("Handled by", `${r.served_by.color} ${r.served_by.version}`)));
  $("receipt-dialog").showModal();
}

$("orders-refresh").addEventListener("click", loadOrders);

/* ---------------------------------------------------------------- admin: stock and customers */
const MAX_STOCK = 9999;

async function loadStock() {
  try {
    products = await api("GET", "/api/products");
    $("stock-msg").textContent = "";
    $("stock-list").replaceChildren(...products.map(stockRow));
    renderStockSum();
  } catch (err) {
    $("stock-msg").textContent = `Couldn't load the products: ${err.message}. Open the tab again to retry.`;
  }
}

function renderStockSum() {
  const out = products.filter((p) => p.stock === 0).length;
  const low = products.filter((p) => p.stock > 0 && p.stock <= LOW_STOCK).length;
  $("stock-sum").textContent = `${products.length} products, ${out} sold out, ${low} running low`;
}

function stockRow(product) {
  const input = el("input", { type: "number", min: 0, max: MAX_STOCK, step: 1, value: product.stock, "aria-label": `Stock of ${product.name}` });
  const note = el("span", { className: "note saved", role: "status" });
  const save = async (stock) => {
    try {
      if (!Number.isInteger(stock) || stock < 0 || stock > MAX_STOCK) throw new Error(`use a whole number from 0 to ${MAX_STOCK}`);
      const updated = await api("PATCH", `/api/products/${encodeURIComponent(product.id)}`, { stock });
      products = products.map((p) => (p.id === updated.id ? updated : p));
      const fresh = stockRow(updated);
      row.replaceWith(fresh);
      fresh.querySelector(".note").textContent = "Saved";
      fresh.querySelector("input").focus();
      renderStockSum();
    } catch (err) {
      note.className = "note msg";
      note.textContent = `Not saved: ${err.message}`;
    }
  };
  const [state, label] = product.stock === 0 ? ["out", "Sold out"] : product.stock <= LOW_STOCK ? ["few", "Running low"] : ["", "In stock"];
  const row = el("li", { className: "panel row" },
    el("img", { src: `/static/img/${encodeURIComponent(product.id)}.svg`, alt: "", width: 70, height: 49 }),
    el("div", { className: "grow" },
      el("strong", { textContent: product.name }),
      el("div", { className: "muted" }, `${product.category}, ${money(product.price_cents)} `, note)),
    el("span", { className: `chip ${state}`, textContent: label }),
    el("form", { className: "stock-form", noValidate: true, onsubmit: (event) => { event.preventDefault(); save(input.value.trim() === "" ? NaN : Number(input.value)); } },
      input,
      el("button", { type: "submit", textContent: "Save", "aria-label": `Save the stock of ${product.name}` }),
      el("button", { type: "button", className: "quiet", textContent: "Mark sold out", "aria-label": `Mark ${product.name} sold out`, disabled: product.stock === 0, onclick: () => save(0) })));
  return row;
}

async function loadCustomers() {
  try {
    const [customers, all] = await Promise.all([api("GET", "/api/users"), api("GET", "/api/orders")]);
    $("customers-msg").textContent = "";
    $("customer-list").replaceChildren(...(customers.length ? customers.map((c) => {
      const own = all.filter((o) => o.user_id === c.id);
      return el("li", { className: "panel row" },
        el("div", { className: "grow" }, el("strong", { textContent: c.name }), el("div", { className: "muted", textContent: c.email })),
        el("span", { className: "muted", textContent: `${own.length} ${own.length === 1 ? "order" : "orders"}` }),
        el("strong", { textContent: money(own.reduce((sum, o) => sum + o.total_cents, 0)) }));
    }) : [el("li", { className: "muted", textContent: "Nobody has signed up yet." })]));
  } catch (err) {
    $("customers-msg").textContent = `Couldn't load the customers: ${err.message}. Open the tab again to retry.`;
  }
}

/* ---------------------------------------------------------------- live system */
const CALLS = 60;
const calls = [];  // newest last: "blue", "green", "other" or "error", plus who answered
const SERVICES = [
  { name: "Frontend", path: "/health" },
  { name: "Users", path: "/api/users/health" },
  { name: "Products", path: "/api/products/health" },
  { name: "Receipts", path: "/api/receipts/health" },
  // X-Target reaches one copy directly (the same test rule the pipeline's smoke test uses).
  { name: "Orders", copy: "blue", path: "/api/orders/health" },
  { name: "Orders", copy: "green", path: "/api/orders/health" },
];

async function checkServices() {
  const cards = await Promise.all(SERVICES.map(async (s) => {
    let health = null;
    try {
      const resp = await fetch(s.path, { headers: s.copy ? { "X-Target": s.copy } : {}, cache: "no-store" });
      if (resp.ok) health = await resp.json();
    } catch { /* unreachable: shown as down */ }
    return el("div", { className: "panel service" },
      el("div", { className: "head", style: "margin:0" },
        el("strong", { textContent: s.name }),
        ...(s.copy ? [el("span", { className: `chip ${s.copy}`, textContent: s.copy })] : [])),
      el("div", { className: "muted mono", textContent: health ? health.version : "no answer" }),
      el("div", { className: `state ${health ? "up" : "down"}`, textContent: health ? "Healthy" : "Down" }));
  }));
  $("services").replaceChildren(...cards);
}

async function measureTraffic() {
  let call = { copy: "", ok: false };
  try {
    const resp = await fetch("/api/orders", { cache: "no-store" });
    if (resp.status === 401) return sessionEnded();
    call = { copy: (resp.headers.get("X-Served-By") || "").split(" ")[0], ok: resp.ok };
  } catch { /* counted as an error */ }
  calls.push(call);
  if (calls.length > CALLS) calls.shift();
  renderTraffic();
}

function renderTraffic() {
  const share = (copy) => Math.round(100 * calls.filter((c) => c.copy === copy).length / Math.max(1, answered));
  const answered = calls.filter((c) => c.copy === "blue" || c.copy === "green").length;
  const errors = calls.filter((c) => !c.ok).length;
  const blue = share("blue");
  const parts = answered ? [["blue", blue], ["green", 100 - blue]].filter(([, percent]) => percent > 0) : [];

  $("split").replaceChildren(...parts.map(([copy, percent]) =>
    el("div", { className: copy, style: `width:${percent}%`, textContent: percent >= 12 ? `${copy === "blue" ? "Blue" : "Green"} ${percent}%` : `${percent}%` })));
  $("split").setAttribute("aria-label", parts.map(([copy, percent]) => `${copy} ${percent}%`).join(", ") || "No calls measured yet");
  $("traffic-count").textContent = `Last ${calls.length} calls, ${errors} ${errors === 1 ? "error" : "errors"}`;

  const padding = Array(CALLS - calls.length).fill({ copy: "", ok: true });
  const visible = matchMedia("(max-width: 560px)").matches ? CALLS / 2 : CALLS;
  $("calls").replaceChildren(...[...padding, ...calls].slice(-visible).map((c) => el("i", { className: c.ok ? c.copy : "error" })));
}

// Runs only while the Live system tab is open and visible.
const watching = () => !$("system").hidden && !document.hidden;
async function trafficLoop() {
  for (;;) { if (watching()) await measureTraffic(); await sleep(1000); }
}
async function servicesLoop() {
  for (;;) { if (watching()) await checkServices(); await sleep(watching() ? 5000 : 500); }
}

/* ---------------------------------------------------------------- tabs and start */
function showTab() {
  const tabs = TABS[user.role];
  const [name] = tabs.find(([id]) => location.hash === `#${id}`) || tabs[0];
  for (const dialog of document.querySelectorAll("dialog[open]")) dialog.close();  // e.g. after pressing Back
  for (const tab of document.querySelectorAll(".tab")) tab.hidden = tab.id !== name;
  $("nav").replaceChildren(...tabs.map(([id, label]) =>
    el("a", { href: `#${id}`, textContent: label, ...(id === name ? { "aria-current": "page" } : {}) })));
  scrollTo(0, 0);

  if (name === "shop") loadProducts();
  if (name === "stock") loadStock();
  if (name === "customers") loadCustomers();
  if (name === "orders") {
    if (selected) selectOrder(selected);
    else $("tracker").replaceChildren(el("p", { className: "muted", textContent: "Select an order to follow it." }));
    loadOrders();
  }
}

for (const button of document.querySelectorAll("[data-close]")) {
  button.addEventListener("click", () => button.closest("dialog").close());
}

async function start() {
  try {
    ({ user } = await api("GET", "/api/users/me"));
  } catch (err) {
    $("boot-msg").textContent = `Couldn't reach the shop: ${err.message}. Reload the page to try again.`;
    return;
  }
  if (!user) { showLogin(); return; }

  $("who").textContent = user.name;
  $("orders-title").textContent = user.role === "admin" ? "Orders" : "My orders";
  $("top").hidden = false;
  addEventListener("hashchange", showTab);
  showTab();
  if (user.role === "admin") { renderTraffic(); trafficLoop(); servicesLoop(); }
}
start();
