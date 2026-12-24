"""Full merged HTML browser test. All network calls intercepted; anonymous fixtures only."""
from argparse import ArgumentParser
from pathlib import Path
from decimal import Decimal, ROUND_HALF_UP
from playwright.sync_api import sync_playwright, expect
from test_stock_plan import Fixture, DATE, ITEMS, assert_plans, buy_page, retry, ERROR_ZH
from copy import deepcopy

PORK=dict(id="pork-uat",code="PORK_UAT",label="UAT Pork",kind="FOOD",unit="kg")
ROUND="2026-12-31"
STORE="UAT Supplier"
ELIGIBLE=["synthetic-worker-A","synthetic-worker-B","synthetic-worker-C","synthetic-worker-D"]
def decimal(x): return Decimal(str(x))
def rounded(x): return x.quantize(Decimal("0.01"),rounding=ROUND_HALF_UP)
class PorkFixture(Fixture):
    def __init__(self,html):
        super().__init__(html)
        self.pork=[]
        self.salary=[]
        self.pork_account=Decimal(0)
    def rpc(self,name,p):
        if name=="shop_owner_board":
            result=super().rpc(name,p)
            result["items"]=ITEMS+[PORK]
            return result
        if name=="shop_owner_account_board":
            return dict(stores=[STORE],orders=[],pending=[],phones={STORE:""})
        if name=="shop_owner_pork_board":
            return dict(items=[PORK],lines=self.pork,rounds=[ROUND,"2027-01-31"],stores=[STORE],
                        account=[dict(month="2026-12",store=STORE,total=float(self.pork_account))] if self.pork_account else [])
        if name=="shop_owner_pork_set":
            farm=p["farm"]; q=p["items"][PORK["id"]]
            assert p["client_id"] and p["round"]==ROUND and farm in ("AD 1","AD 2","AD 3")
            self.pork=[x for x in self.pork if not (x["farm"]==farm and x["status"]=="REQUESTED")]
            if q:
                w=rounded(decimal(q["g"])*decimal(q["n"])/1000)
                self.pork.append(dict(id="uat-"+farm[-1],kind="FOOD",farm=farm,item_id=PORK["id"],
                    item=PORK["label"],qty=float(w),detail=f'猪肉 · {q["g"]}g × {q["n"]}块',status="REQUESTED",round=ROUND))
            return dict(ok=True)
        if name=="shop_owner_pork_buy":
            assert p["received_confirmed"] and p["client_id"] and p["store"]==STORE and p["date"]==DATE
            assert set(p["weights"])==set(p["ids"])
            total=Decimal(0)
            for ident in p["ids"]:
                l=next(x for x in self.pork if x["id"]==ident)
                assert l["status"]=="REQUESTED"
                weight=decimal(p["weights"][ident]);price=decimal(p["prices"][PORK["id"]])
                assert weight==rounded(weight)
                amount=rounded(weight*price)
                total+=amount
                l.update(qty=float(weight),price=float(price),paid_by="开单 · "+STORE,status="CONFIRMED",
                    buy_price=float(price),amount=float(amount),closed_on=DATE,date_type="DELIVERY",purchase_date=DATE)
                self.salary.append(dict(farm=l["farm"],amount=amount,workers=ELIGIBLE.copy()))
            self.pork_account+=total
            return dict(total=float(total))
        if name=="shop_owner_purchase_history":
            rows=[x for x in self.pork if x["status"]=="CONFIRMED"]
            return dict(rows=rows,products=[PORK["label"]],workers=[],total=len(rows))
        return super().rpc(name,p)

def verify(browser,html,width):
    f=PorkFixture(html)
    page=f.attach(browser,width=width)
    page.evaluate("window.open=(url)=>{window.__uatWa=url;return null}")
    page.locator('#app button[onclick="Owner.go(\'buyhub\')"]').click()
    page.locator('#app button[onclick="Owner.go(\'shop\')"]').click()
    page.locator('#app button[onclick="Owner.porkOpen()"]').click()
    for i,(g,n,txt) in enumerate([(330,3,"0.99kg"),(250,3,"0.75kg"),(510,3,"1.53kg")],1):
        k=f'AD {i}|{PORK["id"]}'
        field=page.locator(f'input[data-k="{k}"]')
        field.fill(str(g));field.press("Tab")
        for _ in range(n-1):page.locator(f'button[data-k="{k}"][onclick="Owner.porkN(this.dataset.k,1)"]').click()
        expect(page.locator("#app")).to_contain_text("= "+txt)
    page.locator('button[onclick="Owner.porkSave()"]').click()
    expect(page.locator("#porkMsg")).to_have_value(__import__('re').compile(r"合计：UAT Pork 3\.27kg"))
    ordered=[p for n,p in f.calls if n=="shop_owner_pork_set"]
    assert len(ordered)==3
    assert [x["items"][PORK["id"]] for x in ordered]==[{"g":330,"n":3},{"g":250,"n":3},{"g":510,"n":3}]
    msg=page.locator("#porkMsg").input_value()
    for x in ("0.99kg","0.75kg","1.53kg","3.27kg"): assert x in msg
    page.locator('button[onclick="Owner.porkWa()"]').click()
    from urllib.parse import unquote
    assert unquote(page.evaluate("window.__uatWa").split("?text=")[1])==msg
    page.locator('button[onclick="Owner.porkArrive()"]').click()
    box=page.locator("#modalBox")
    box.locator('input[onchange="Owner.porkTick(\'uat-2\',this.checked)"]').uncheck()
    box.locator('input[data-w="uat-1"]').fill("1.025")
    box.locator('input[data-w="uat-3"]').fill("1.51")
    box.locator('input[data-p="pork-uat"]').fill("28.50")
    box.locator('input[onchange="Owner.porkOk(this.checked)"]').check()
    expect(box.locator('button[onclick="Owner.porkArriveSave()"]')).to_be_disabled()
    box.locator('input[data-w="uat-1"]').fill("1.02")
    expect(box).to_contain_text("RM72.11")
    # Independent stock-plan LIST failure during a successful pork receipt refresh.
    f.read_modes.append("network")
    box.locator('button[onclick="Owner.porkArriveSave()"]').click()
    expect(page.locator("#app")).to_contain_text("RM72.11")
    expect(page.locator("#porkMsg")).to_have_value(__import__('re').compile(r"合计：UAT Pork 0\.75kg"))
    assert f.pork_account==Decimal("72.11") and len(f.salary)==2
    assert {x["id"] for x in f.pork if x["status"]=="REQUESTED"}=={"uat-2"}
    page.evaluate("Owner.go('buy')")
    expect(page.locator("#app")).to_contain_text(ERROR_ZH)
    retry(page);assert_plans(page,2)
    assert len([1 for n,p in f.calls if n=="shop_owner_pork_buy"])==1
    page.evaluate("Owner.porkOpen()")
    page.locator('button[onclick="Owner.porkArrive()"]').click()
    box.locator('input[data-w="uat-2"]').fill("0.73")
    box.locator('input[data-p="pork-uat"]').fill("28.50")
    box.locator('input[onchange="Owner.porkOk(this.checked)"]').check()
    expect(box).to_contain_text("RM20.81")
    box.locator('button[onclick="closeModal()"]').click()
    assert len([1 for n,p in f.calls if n=="shop_owner_pork_buy"])==1
    page.locator('button[onclick="Owner.porkArrive()"]').click()
    box.locator('input[data-w="uat-2"]').fill("0.73")
    box.locator('input[data-p="pork-uat"]').fill("28.50")
    box.locator('input[onchange="Owner.porkOk(this.checked)"]').check()
    box.locator('button[onclick="Owner.porkArriveSave()"]').click()
    expect(page.locator("#app")).to_contain_text("RM92.92")
    assert f.pork_account==sum(s["amount"] for s in f.salary)==Decimal("92.92")
    assert all(s["workers"]==ELIGIBLE for s in f.salary)
    assert sum(decimal(x["qty"]) for x in f.pork)==Decimal("3.26")
    assert len([1 for n,p in f.calls if n=="shop_owner_pork_buy"])==2
    assert len(f.plans)==2 and not f.orders and not f.batches and not f.payments
    page.evaluate("Owner.historyOpen()")
    for w in ("1.02kg","0.73kg","1.51kg"):expect(page.locator("#app")).to_contain_text(w)
    page.locator('button[data-id="uat-2"][onclick="Owner.historyEditOpen(this.dataset.id)"]').click()
    expect(box).to_contain_text("0.73kg")
    box.get_by_role("button",name="关闭",exact=True).click()
    page.get_by_role("button",name="EN",exact=True).click()
    expect(page.locator("#app")).to_contain_text("0.73kg")
    f.finish()
    print(f"PASS {width}px: full HTML real browser, 3 farms, WhatsApp capture, 0.01kg, partial/cancel/remainder, stock failure recovery, RM92.92 mock vendor and Salary, actual-weight history, EN/ZH; no production API.")

if __name__=="__main__":
    arg=ArgumentParser();arg.add_argument("--html",type=Path,required=True);arg.add_argument("--chromium");args=arg.parse_args()
    with sync_playwright() as pw:
        browser=pw.chromium.launch(executable_path=args.chromium,args=["--no-sandbox"])
        print("Chromium",browser.version)
        for width in (390,1366):verify(browser,args.html.read_text(),width)
        browser.close()
