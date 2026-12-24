"""Run locally with Python Playwright and Chromium. All RPCs use anonymous fixtures."""

from argparse import ArgumentParser
from collections import Counter, deque
from copy import deepcopy
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

URL = "http://kedai.test/"
DATE = "2026-12-23"
ERROR_ZH = "备货计划读取失败"
ERROR_EN = "Stock plans could not be loaded"
EMPTY = "没有要买的。👍"
ITEMS = [
    dict(id="item-a", code="GLOVES", label="UAT Gloves", kind="FARM", unit="PAIR"),
    dict(id="item-b", code="ROPE", label="UAT Rope", kind="FARM", unit="PCS"),
    dict(id="item-c", code="HOSE", label="UAT Hose", kind="FARM", unit="PCS"),
]

CLIENT = """
window.supabase = {
  createClient() {
    return {
      auth: { getSession: async () => ({data: {session: {user:{id:'fixture-owner'}}}}) },
      async rpc(name, params) {
        const res = await fetch('/__rpc/' + name, {
          method: 'POST', headers: {'Content-Type': 'application/json'},
          body: JSON.stringify(params || {}),
        });
        return res.json();
      },
    };
  }
};
"""


def ok(data):
    return dict(data=data, error=None)


def plan(plan_id, item, qty, **fields):
    return dict(id=plan_id, option_id=item["id"], item=item["label"], qty=qty,
                created_at=DATE + "T03:00:00Z", **fields)


class Fixture:
    def __init__(self, html):
        self.html = html
        self.plans = [plan("plan-a", ITEMS[0], 4), plan("plan-b", ITEMS[1], 3)]
        self.orders = []
        self.batches = []
        self.payments = []
        self.links = []
        self.lines = []
        self.calls = []
        self.pending_reads = {}
        self.read_modes = deque()
        self.denied = []
        self.errors = []
        self.context = None

    def attach(self, browser, width=390):
        self.context = browser.new_context(
            viewport={"width": width, "height": 840}, service_workers="block")
        self.context.add_init_script("""
            localStorage.setItem('runcit_tab', '"mgmt"');
            localStorage.setItem('runcit_mgmt_lang', '"zh"');
        """)
        self.context.route("**/*", self.route)
        page = self.context.new_page()
        page.on("pageerror", lambda problem: self.errors.append(str(problem)))
        page.on("dialog", lambda dialog: dialog.accept())
        page.goto(URL)
        expect(page.locator("#app")).to_contain_text("四大工作入口")
        return page

    def route(self, route):
        url = route.request.url
        if url == URL:
            route.fulfill(content_type="text/html", body=self.html)
            return
        if url.startswith("https://cdn.jsdelivr.net/npm/@supabase/"):
            route.fulfill(content_type="application/javascript", body=CLIENT)
            return
        if not url.startswith(URL + "__rpc/"):
            self.denied.append(url)
            route.abort()
            return
        name = url.rsplit("/", 1)[-1]
        p = (route.request.post_data_json or {}).get("p", {})
        self.calls.append((name, deepcopy(p)))
        try:
            if name == "shop_owner_stock_plan" and p["action"] == "LIST":
                mode = self.read_modes.popleft() if self.read_modes else "ok"
                if mode == "network":
                    route.abort("internetdisconnected")
                    return
                if mode == "rpc-error":
                    route.fulfill(json=dict(data=None, error=dict(message="Fixture RPC failure")))
                    return
                if mode == "malformed":
                    route.fulfill(json=ok({"plans": self.plans}))
                    return
                if mode == "malformed-row":
                    route.fulfill(json=ok([None]))
                    return
                if mode == "hold":
                    self.pending_reads["first"] = route
                    return
            route.fulfill(json=ok(self.rpc(name, p)))
        except (AssertionError, KeyError, ValueError) as error:
            self.errors.append(f"{name}: {error}")
            route.fulfill(json=dict(data=None, error=dict(message=str(error))))

    def count(self, name, action):
        return sum(rpc == name and payload.get("action") == action for rpc, payload in self.calls)

    def writes(self):
        return Counter((name, p["action"]) for name, p in self.calls
                       if name in ("shop_owner_stock_plan", "shop_owner_wh")
                       and p.get("action") != "LIST")

    def rpc(self, name, p):
        if name == "shop_owner_board":
            return dict(today=DATE, trip_day=3, me={"role": "OWNER"}, items=ITEMS,
                        lines=self.lines, workers={}, all_workers=[], deliveries=[])
        if name == "shop_owner_wh_board":
            stocks = []
            for item in ITEMS:
                rows = [batch for batch in self.batches if batch["option_id"] == item["id"]]
                stocks.append(dict(item_id=item["id"], item=item["label"], unit=item["unit"],
                                   opening_confirmed=True, physical=sum(x["on_hand"] for x in rows),
                                   reserved=0, inbound=0, cost=sum(x["on_hand"] * x["unit_cost"] for x in rows)))
            return dict(links=[], orders=self.orders, policy=[
                dict(option_id=item["id"], stock_managed=True, opening_confirmed=True) for item in ITEMS
            ], stock=stocks, batches=self.batches, order_payments=self.links)
        if name == "shop_owner_money":
            return dict(payments=self.payments, **{key: [] for key in (
                "topups", "settles", "reimbs", "suppliers", "unpaid_buys", "refunds",
                "refund_promises", "refund_remittances")})
        if name == "shop_owner_wh_phones" or name == "salary_cash_to_hand":
            return []
        if name == "shop_owner_account_board":
            return dict(stores=[], orders=[], pending=[])
        if name == "topupgo_v1" and p == dict(mode="owner", action="read"):
            return dict(jobs=[])
        if name == "shop_owner_stock_plan":
            if p["action"] == "LIST":
                return self.plans
            if p["action"] == "ADD":
                assert set(p) == {"action", "item_id", "qty", "stock_spec", "note"}
                item = next(i for i in ITEMS if i["id"] == p["item_id"])
                self.plans.append(plan("plan-new", item, p["qty"], note=p["note"],
                                       stock_spec=p["stock_spec"]))
                return dict(ok=True)
            if p["action"] == "CANCEL":
                target = self.remove_plan(p["plan_id"])
                assert target["id"] == p["plan_id"]
                return dict(ok=True)
            if p["action"] == "BUY":
                w = p["wh"]
                assert w["action"] == "QUICK_STOCK" and w["received_verified"] is True and w["op_id"]
                assert w["allocations"] == [] and w["standard_purchase"] is True
                target = self.remove_plan(p["plan_id"])
                assert target["option_id"] == w["item_id"] and target["qty"] == w["qty"]
                q, unit = w["qty"], w["unit_cost"]
                cost = round(q * unit, 2)
                order_id = "order-" + target["id"]
                order = dict(id=order_id, option_id=target["option_id"], item=target["item"], qty=q,
                             received_qty=q, remaining=0, received_cost=cost, original_received_cost=cost,
                             paid=0, supplier="UAT Supplier", ref=w["ref"], ordered_on=w["date"])
                self.orders.append(order)
                self.batches.append(dict(id="batch-" + target["id"], order_id=order_id,
                                         option_id=target["option_id"], on_hand=q, original_qty=q,
                                         reserved=0, unit_cost=unit, received_on=w["date"], source="PURCHASE"))
                if w["payment_status"] == "PAID":
                    assert w["payer"] == "Petty Cash"
                    return dict(ok=True, pay_id=self.record_payment(order, w["payer"], cost, w["date"], w["ref"]))
                assert w["payment_status"] == "UNPAID" and w["payer"] == ""
                return dict(ok=True, pay_id=None)
        if name == "shop_owner_wh" and p["action"] == "PAY":
            order = next(o for o in self.orders if o["id"] == p["order_id"])
            assert p["amount"] == order["received_cost"] - order["paid"] and p["op_id"]
            return dict(ok=True, pay_id=self.record_payment(order, p["payer"], p["amount"], p["date"], p["ref"]))
        raise AssertionError(f"Unexpected RPC {name} {p}")

    def remove_plan(self, plan_id):
        target = next((x for x in self.plans if x["id"] == plan_id), None)
        assert target is not None, "Unknown or already consumed plan"
        self.plans.remove(target)
        return target

    def record_payment(self, order, payer, amount, date, ref):
        source = "PETTY" if payer == "Petty Cash" else "ADVANCE"
        pay_id = "pay-" + order["id"]
        order["paid"] += amount
        self.payments.append(dict(id=pay_id, payer=payer, source=source, amount=amount,
                                  reimbursement_due=0 if source == "PETTY" else amount,
                                  reimbursed_amount=0, reimbursement_history=[]))
        self.links.append(dict(order_id=order["id"], payment_id=pay_id, gross=amount, net=amount,
                               payer=payer, source=source, date=date, ref=ref))
        return pay_id

    def finish(self):
        assert not self.errors, self.errors
        assert not any("supabase.co/" in url for url in self.denied), self.denied
        self.context.close()


def page_body(page):
    return page.locator("#app")


def buy_page(page):
    page.locator("#app button[onclick=\"Owner.go('buyhub')\"]").click()
    page.locator("#app button[onclick=\"Owner.go('shop')\"]").click()
    page.locator("#app button[onclick=\"Owner.go('buy',{tab:'buy'})\"]").click()


def plan_buttons(page, action="Buy"):
    return page.locator(f'#app button[onclick="Owner.plan{action}(this.dataset.id)"]')


def assert_plans(page, count):
    expect(plan_buttons(page)).to_have_count(count)
    expect(page.locator("button[onclick=\"Owner.whTab('buy')\"]")).to_have_text(f"待购买 · {count}")


def retry(page):
    page.locator("#app [role=status]").get_by_role("button", name="重试", exact=True).click()
    page.wait_for_function("!document.body.classList.contains('busy')")


def concurrent_clicks(locator):
    # Exercise the actual button events twice in the same browser task while RPC is pending.
    locator.evaluate("""button => {
        button.click();
        button.dispatchEvent(new MouseEvent('click', {bubbles:true, cancelable:true}));
    }""")


def buy_plan(page, plan_id, qty, price, payment, ref):
    plan_buttons(page).locator(f"xpath=self::*[@data-id='{plan_id}']").click()
    expect(page.locator("#wf_qty")).to_have_value(str(qty))
    page.locator("#wf_unit_cost").fill(str(price))
    page.locator(f'[name=payment_choice][value="{payment}"]').check()
    page.locator("#wf_ref").fill(ref)
    page.locator("#wf_received_verified").check()
    # Double form submit keeps the production submit event and also exercises WHBusy.
    page.locator("#whform").evaluate("""form => {
        form.requestSubmit();
        form.requestSubmit();
    }""")
    expect(page.locator("#modalOverlay.on")).to_have_count(0)
    page.wait_for_function("!document.body.classList.contains('busy')")


def verify_reads(browser, fixed, baseline=None):
    if baseline:
        original = Fixture(baseline)
        page = original.attach(browser)
        buy_page(page)
        assert_plans(page, 2)
        original.read_modes.append("network")
        page.evaluate("Owner.refresh()")
        assert_plans(page, 0)
        expect(page_body(page)).to_contain_text(EMPTY)
        assert len(original.plans) == 2 and not original.writes()
        original.finish()
        print("PASS baseline: v219 turns a network failure with two existing plans into an empty list.")

    fixture = Fixture(fixed)
    fixture.read_modes.append("network")
    page = fixture.attach(browser)
    expect(page_body(page)).to_contain_text(ERROR_ZH)
    expect(page.locator("#app button[onclick=\"Owner.go('buyhub')\"] .mg-stat")).to_contain_text("—")
    buy_page(page)
    expect(page.locator("button[onclick=\"Owner.whTab('buy')\"]")).to_have_text("待购买 · —")
    expect(page_body(page)).not_to_contain_text(EMPTY)
    expect(plan_buttons(page)).to_have_count(0)
    page.get_by_role("button", name="EN", exact=True).click()
    expect(page_body(page)).to_contain_text(ERROR_EN)
    page.get_by_role("button", name="中文", exact=True).click()
    retry(page)
    assert_plans(page, 2)
    expect(page_body(page)).to_contain_text("UAT Gloves")
    expect(page_body(page)).to_contain_text("UAT Rope")
    expect(page_body(page)).not_to_contain_text(ERROR_ZH)
    print("PASS mobile: network failure, unknown counts through navigation, EN/ZH notice, retry restores both rows.")

    for mode in ("rpc-error", "malformed", "malformed-row"):
        fixture.read_modes.append(mode)
        page.evaluate("Owner.refresh()")
        expect(page_body(page)).to_contain_text(ERROR_ZH)
        expect(plan_buttons(page)).to_have_count(0)
        expect(page_body(page)).not_to_contain_text(EMPTY)
        retry(page)
        assert_plans(page, 2)
    print("PASS read errors: RPC error, wrong response type and malformed row all recover without stale actions.")

    fixture.lines.append(dict(id="request-1", item_id="item-c", item="UAT Hose", kind="FARM",
                              status="REQUESTED", qty=2, farm="AD 1", trip=1))
    fixture.read_modes.append("rpc-error")
    page.evaluate("Owner.refresh()")
    expect(page_body(page)).to_contain_text(ERROR_ZH)
    expect(page_body(page)).to_contain_text("UAT Hose")
    expect(page_body(page)).not_to_contain_text(EMPTY)
    expect(plan_buttons(page)).to_have_count(0)
    print("PASS partial read failure leaves regular purchase requests accessible.")

    fixture.lines.clear()
    fixture.plans.clear()
    retry(page)
    assert_plans(page, 0)
    expect(page_body(page)).to_contain_text(EMPTY)
    expect(page_body(page)).not_to_contain_text(ERROR_ZH)
    assert not fixture.writes()
    fixture.finish()
    print("PASS successfully loaded [] shows the normal empty state; recovery issued zero writes.")


def verify_overlap(browser, fixed):
    fixture = Fixture(fixed)
    page = fixture.attach(browser, width=1366)
    buy_page(page)
    assert_plans(page, 2)
    fixture.read_modes.append("hold")
    with page.expect_request("**/__rpc/shop_owner_stock_plan"):
        page.evaluate("void (window.olderRefresh = Owner.refresh())")
    page.evaluate("Owner.refresh()")
    fixture.pending_reads.pop("first").abort("internetdisconnected")
    page.evaluate("window.olderRefresh")
    assert_plans(page, 2)
    expect(page_body(page)).not_to_contain_text(ERROR_ZH)
    assert not fixture.writes()
    fixture.finish()
    print("PASS desktop: late failure from an older refresh cannot overwrite the newer successful list.")


def verify_writes(browser, fixed):
    fixture = Fixture(fixed)
    page = fixture.attach(browser, width=1366)
    page.locator("#app button[onclick=\"Owner.go('warehouse')\"]").click()
    page.locator("#app button[onclick=\"Owner.whPickStart('PLAN')\"]").click()
    page.locator("#app button[data-kind=FARM]").click()
    page.locator("#wh-policy-list button[data-id=item-c]").click()
    page.locator("#pa-qty").fill("6")
    page.locator("#modalBox input[maxlength='200']").fill("Anonymous test")
    fixture.read_modes.append("network")
    concurrent_clicks(page.locator("#pa-ok"))
    expect(page_body(page)).to_contain_text(ERROR_ZH)
    assert fixture.count("shop_owner_stock_plan", "ADD") == 1
    assert len(fixture.plans) == 3 and not fixture.orders and not fixture.batches and not fixture.payments
    page.locator("#wh-policy-list button[data-id=item-c]").click()
    expect(page.locator("#modalOverlay.on")).to_have_count(0)
    expect(page.locator("#toast")).to_contain_text(ERROR_ZH)
    assert fixture.count("shop_owner_stock_plan", "ADD") == 1
    retry(page)
    page.evaluate("Owner.go('home')")
    buy_page(page)
    assert_plans(page, 3)
    expect(page_body(page)).to_contain_text("Anonymous test")
    print("PASS ADD: double click sends one ADD, no stock/payment, and read retry reveals the saved row.")

    fixture.read_modes.append("rpc-error")
    concurrent_clicks(plan_buttons(page, "Cancel").locator("xpath=self::*[@data-id='plan-new']"))
    expect(page_body(page)).to_contain_text(ERROR_ZH)
    assert fixture.count("shop_owner_stock_plan", "CANCEL") == 1
    retry(page)
    assert_plans(page, 2)
    assert {p["id"] for p in fixture.plans} == {"plan-a", "plan-b"}
    assert not fixture.orders and not fixture.batches and not fixture.payments
    print("PASS CANCEL: one write, cancelled row stays gone after retry, warehouse and payments untouched.")

    fixture.read_modes.append("network")
    buy_plan(page, "plan-a", 4, 2.5, "Petty Cash", "UAT-A")
    expect(page_body(page)).to_contain_text(ERROR_ZH)
    expect(page_body(page)).not_to_contain_text(EMPTY)
    assert fixture.count("shop_owner_stock_plan", "BUY") == 1
    assert len(fixture.orders) == len(fixture.batches) == len(fixture.payments) == 1
    assert fixture.payments[0]["amount"] == 10 and fixture.payments[0]["source"] == "PETTY"
    assert fixture.batches[0]["on_hand"] == 4
    retry(page)
    assert_plans(page, 1)
    expect(page_body(page)).to_contain_text("UAT Rope")
    expect(page_body(page)).not_to_contain_text("UAT Gloves")
    print("PASS paid BUY: one receipt, four units in stock, one RM 10.00 Petty Cash payment; LIST retry does not repeat BUY.")

    buy_plan(page, "plan-b", 3, 5, "UNPAID", "UAT-B")
    assert_plans(page, 0)
    expect(page_body(page)).to_contain_text(EMPTY)
    assert fixture.count("shop_owner_stock_plan", "BUY") == 2
    assert len(fixture.batches) == 2 and fixture.batches[1]["on_hand"] == 3
    assert len(fixture.payments) == 1 and fixture.orders[1]["paid"] == 0
    page.evaluate("Owner.go('whinventory')")
    expect(page_body(page)).to_contain_text("UAT Gloves")
    expect(page_body(page)).to_contain_text("UAT Rope")
    print("PASS unpaid BUY: three units in stock, RM 15.00 supplier balance, no immediate payment.")

    page.evaluate("Owner.go('whorders')")
    card = page.locator("#app .card").filter(has_text="UAT Rope")
    expect(card).to_contain_text("RM 15.00 / RM 0.00")
    card.locator("button[data-wh=PAY]").click()
    page.locator("#wf_amount").fill("15")
    page.locator("#wf_payer").select_option("TBF")
    page.locator("#wf_ref").fill("UAT-B-PAID")
    fixture.read_modes.append("network")
    page.locator("#whform").evaluate("form => {form.requestSubmit(); form.requestSubmit()}")
    page.wait_for_function("!document.body.classList.contains('busy')")
    expect(card).to_contain_text("RM 15.00 / RM 15.00")
    assert len(fixture.payments) == 2 and fixture.payments[1]["reimbursement_due"] == 15
    page.evaluate("Owner.go('buy')")
    expect(page_body(page)).to_contain_text(ERROR_ZH)
    retry(page)
    assert_plans(page, 0)
    assert fixture.writes() == Counter({
        ("shop_owner_stock_plan", "ADD"): 1,
        ("shop_owner_stock_plan", "CANCEL"): 1,
        ("shop_owner_stock_plan", "BUY"): 2,
        ("shop_owner_wh", "PAY"): 1,
    }), fixture.writes()
    assert len(fixture.batches) == 2 and len(fixture.payments) == 2
    fixture.finish()
    print("PASS later PAY: one RM 15.00 management advance; LIST failure/retry never resubmits the payment.")


def main():
    parser = ArgumentParser()
    parser.add_argument("--html", type=Path, default=Path(__file__).with_name("KedaiRuncit.html"))
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--chromium", help="Path to a local Chromium binary, if supplied")
    args = parser.parse_args()
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=args.chromium, args=["--no-sandbox"])
        print(f"Chromium {browser.version} | isolated RPC fixture | widths 390 and 1366")
        html = args.html.read_text()
        verify_reads(browser, html, args.baseline.read_text() if args.baseline else None)
        verify_overlap(browser, html)
        verify_writes(browser, html)
        browser.close()


if __name__ == "__main__":
    main()
