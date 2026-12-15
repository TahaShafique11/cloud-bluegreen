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

/* ---------------------------------------------------------------- shop */
const MAX_QUANTITY = 99;
let products = [];
let customers = [];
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
  $("products").replaceChildren(...shown.map((p) => el("article", { className: "product" },
    el("img", { src: `/static/img/${encodeURIComponent(p.id)}.svg`, alt: "", width: 200, height: 140 }),
    el("div", { className: "info" },
      el("h2", { textContent: p.name }),
      el("p", { className: "muted", textContent: p.description }),
      el("div", { className: "buy" },
        el("span", { className: "price", textContent: money(p.price_cents) }),
        el("button", { type: "button", textContent: "Add", "aria-label": `Add ${p.name}`, onclick: () => changeCart(p.id, 1) }))))));
}

function changeCart(id, by) {
  const quantity = Math.min((cart[id] || 0) + by, MAX_QUANTITY);
  if (quantity > 0) cart[id] = quantity; else delete cart[id];
  saved.set("cart", cart);
  $("cart-msg").textContent = "";
  renderCart();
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
    renderProducts();
    renderCart();
  } catch (err) {
    $("products").replaceChildren(el("p", { className: "msg", textContent: `Couldn't load the products: ${err.message}. Reload the page to try again.` }));
  }
}

async function loadCustomers(selectId = saved.get("customer", "")) {
  try {
    customers = await api("GET", "/api/users");
  } catch (err) {
    $("cart-msg").textContent = `Couldn't load the customers: ${err.message}.`;
    return;
  }
  $("customer").replaceChildren(new Option(customers.length ? "Choose a customer" : "No customers yet", ""),
    ...customers.map((c) => new Option(c.name, c.id)));
  $("customer").value = customers.some((c) => c.id === selectId) ? selectId : "";
}

$("customer").addEventListener("change", () => saved.set("customer", $("customer").value));
$("new-customer").addEventListener("click", () => $("customer-dialog").showModal());

$("customer-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  try {
    const user = await api("POST", "/api/users", { name: $("customer-name").value, email: $("customer-email").value });
    saved.set("customer", user.id);
    await loadCustomers(user.id);
    event.target.reset();
    $("customer-msg").textContent = "";
    $("cart-msg").textContent = "";
    $("customer-dialog").close();
  } catch (err) {
    $("customer-msg").textContent = `Couldn't save: ${err.message}.`;
  }
});

$("place-order").addEventListener("click", async (event) => {
  const items = products.filter((p) => cart[p.id]).map((p) => ({ product_id: p.id, quantity: cart[p.id] }));
  if (!items.length) { $("cart-msg").textContent = "Add a product first."; return; }
  if (!$("customer").value) { $("cart-msg").textContent = "Choose a customer, or add a new one."; return; }

  const button = event.target;
  button.disabled = true;  // one click, one order
  try {
    const order = await api("POST", "/api/orders", { user_id: $("customer").value, items });
    cart = {};
    saved.set("cart", cart);
    $("cart-msg").textContent = "";
    renderCart();
    selected = order;
    location.hash = "#orders";
  } catch (err) {
    $("cart-msg").textContent = `Couldn't place the order: ${err.message}.`;
  } finally {
    button.disabled = false;
  }
});

/* ---------------------------------------------------------------- orders */
let orders = [];
let selected = null;  // the order shown in the progress panel

const customerName = (id) => (customers.find((c) => c.id === id) || { name: `Customer ${id}` }).name;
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
  if (!orders.length) {
    $("order-list").replaceChildren(el("p", { className: "muted", textContent: "No orders yet. Place one from the Shop tab." }));
    return;
  }
  $("order-list").replaceChildren(...orders.map((o) => el("button", {
    type: "button",
    className: "order",
    "aria-pressed": String(Boolean(selected) && selected.id === o.id),
    onclick: () => { selectOrder(o); renderOrders(); },
  },
    el("strong", { textContent: customerName(o.user_id) }),
    el("strong", { className: "right", textContent: money(o.total_cents) }),
    el("span", { className: "muted", textContent: summary(o) }),
    el("span", { className: "right" }, copyChip(o.served_by)),
    el("span", { className: "muted", textContent: time(o.created_at) }))));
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
    el("dl", {}, ...row("Order", r.receipt_for_order), ...row("Customer", customerName(r.user_id)), ...row("Date", time(r.ordered_at))),
    el("dl", {}, ...r.items.flatMap((i) => row(`${i.quantity} × ${i.name}`, money(i.price_cents * i.quantity)))),
    el("dl", {}, ...row("Total", money(r.total_cents), "sum")),
    el("dl", {}, ...row("Handled by", `${r.served_by.color} ${r.served_by.version}`)));
  $("receipt-dialog").showModal();
}

$("orders-refresh").addEventListener("click", loadOrders);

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
async function showTab() {
  const name = ["shop", "orders", "system"].find((t) => location.hash === `#${t}`) || "shop";
  for (const dialog of document.querySelectorAll("dialog[open]")) dialog.close();  // e.g. after pressing Back
  for (const tab of document.querySelectorAll(".tab")) tab.hidden = tab.id !== name;
  for (const link of document.querySelectorAll("nav a")) {
    if (link.dataset.tab === name) link.setAttribute("aria-current", "page"); else link.removeAttribute("aria-current");
  }
  scrollTo(0, 0);
  if (name === "orders") {
    if (selected) selectOrder(selected);
    else $("tracker").replaceChildren(el("p", { className: "muted", textContent: "Select an order to follow it." }));
    await loadOrders();
  }
}

for (const button of document.querySelectorAll("[data-close]")) {
  button.addEventListener("click", () => button.closest("dialog").close());
}
addEventListener("hashchange", showTab);

renderTraffic();
loadProducts();
loadCustomers().then(showTab);
trafficLoop();
servicesLoop();
