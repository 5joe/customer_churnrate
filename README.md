# Zuri: SaaS Revenue & Churn Analytics

A two-page Power BI dashboard, built on reconciled SQL views, that answers two questions for a SaaS business: **how is recurring revenue moving?** and **why are customers cancelling, and how much of that can we save?**

![Executive dashboard](images/executive-dashboard.png)
![Churn and cancellations dashboard](images/churn-cancellations-dashboard.png)

<!-- Add the two dashboard screenshots to an /images folder and keep the names above, or update the paths. -->

---

## What it does

| Page | Question it answers | Main visuals |
|---|---|---|
| **Executive dashboard** | Is MRR growing, and what is driving it? | KPI cards with prior-month comparison, closing MRR with MoM growth, MRR bridge (waterfall), gross added vs gross lost, SaaS quick ratio, monthly detail table |
| **Churn & cancellations** | Why do customers leave, and what do we recover? | KPI cards, saved vs lost MRR by month with save-rate line, reasons for cancelling, saved MRR by save offer, net lost MRR by customer tenure, competitors named |

Both pages share one colour theme, a month slicer, and tooltips on every chart.

## Headline numbers

Taken from the data in this project (Jan 2022 to Oct 2026, 58 months):

| Metric | Value |
|---|---|
| Closing MRR (Oct 2026) | $10.27M |
| ARR run rate (closing MRR x 12) | $123.2M |
| Net new MRR (Oct 2026) | $363.3K |
| SaaS quick ratio (Oct 2026) | about 5.06 |
| Cancellation requests (all time) | 4,202 |
| MRR at risk / saved / net lost | $1.80M / $266K / $1.53M |

## Metrics explained

| Metric | Definition |
|---|---|
| **MRR bridge** | Opening MRR + new + reactivation + expansion + price change - contraction - churn = closing MRR |
| **Net new MRR** | Closing MRR minus opening MRR for the month |
| **MoM growth %** | Net new MRR divided by opening MRR |
| **ARR run rate** | Closing MRR x 12 (an annualised run rate, not recognised revenue) |
| **SaaS quick ratio** | Gross MRR added divided by gross MRR lost. Above 4 is a common healthy benchmark |
| **MRR at risk** | MRR attached to customers who requested cancellation |
| **Saved MRR** | MRR kept after a save attempt |
| **Net lost MRR** | MRR at risk minus saved MRR |
| **MRR save rate** | Saved MRR divided by MRR at risk |
| **Logo save rate** | Saved requests divided by total requests |

## Data model

Three SQL views feed Power BI in **Import** mode, alongside a date table and a measures table.

```
vw_exec_monthly_kpis        one row per month: MRR movements, growth, quick ratio
vw_churn_cancellations      one row per cancellation request: reason, tenure, offer, outcome
dim_date                    calendar table for time comparisons
Bridge Items                small table that drives the MRR bridge visual
```

<!-- Update the view names above if yours differ, and add the third view's name. -->

## SQL: reconciliation first

The most important part of this project is that the numbers tie out. Early on, the dashboard totals did not match the source data. Checking the data showed that **28 records were being counted in the wrong direction**: rows in the contraction column held positive values, which were really MRR increases. They are now treated as expansion in the monthly aggregation.

```sql
-- Monthly aggregation (excerpt): positive "contraction" rows count as expansion
SUM(COALESCE(expansion_mrr, 0) + GREATEST(COALESCE(contraction_mrr, 0), 0)) AS expansion_mrr_usd,
SUM(ABS(LEAST(COALESCE(contraction_mrr, 0), 0)))                            AS contraction_mrr_usd
```

A check then confirms every month reconciles (opening + net new = closing). It returns no rows:

```sql
SELECT month_start
FROM vw_exec_monthly_kpis
WHERE ROUND(opening_mrr_usd + net_new_mrr_usd - closing_mrr_usd, 2) <> 0;
```

## A data limitation worth knowing

In the cancellations data, the `save_offer` field is filled in **only for customers who were saved**. Every offer therefore shows a 100% success rate, and a true acceptance rate cannot be calculated. The dashboard shows **saved MRR by offer** instead, which is accurate. The fix is upstream: record the offer *presented*, not only the offer accepted. This also matters for any predictive model, because the field would otherwise leak the outcome.

## Power BI approach

- **Month-based KPI cards.** Cards read the selected month and compare it with the prior month, for example `Net New MRR`, `Saved MRR (month)` and their delta labels, such as "▲ 3.7% vs prior month".
- **Selected month pattern.** `MAX(month_start)` or `MAX(request_month)` drives the cards. Trend charts ignore the slicer (Edit interactions set to None), so they always show the full history.
- **Variables before filters.** Measures store the selected month in a `VAR` before `CALCULATE`, which avoids the "PLACEHOLDER used in a True/False expression" error.
- **Tooltips.** Standard tooltips (not report-page tooltips) add context such as request counts, save rate and average tenure, which keeps the report fast.
- **Performance.** The page loads in about 2.5 seconds, and individual queries run in 30 to 200 ms (measured with Performance Analyzer).

Example measure:

```dax
Period Quick Ratio =
DIVIDE (
    [Total New MRR] + [Total Expansion MRR],
    ABS ( [Total Contraction MRR] ) + ABS ( [Total Churned MRR] )
)
```

## What the churn analysis shows

- Payment failure is the biggest source of lost MRR, and most of it is never recovered.
- Customers with 12+ months of tenure account for the largest share of net lost MRR.
- Discounts, pauses and plan downgrades each recover a meaningful amount of MRR. Their cost and value can be compared once offers-presented data exists.

<!-- Re-check these against your final filters (all years vs one year) before publishing. -->

## Repository structure

```
sql/            view definitions and the reconciliation check
powerbi/        the .pbix report
images/         dashboard screenshots
docs/           exported PDF of each page (optional)
README.md
```

<!-- Update this to match your actual folders and file names. -->

## How to run it

1. Create the SQL views in your database (`sql/`).
2. Run the reconciliation query and confirm it returns no rows.
3. Open the `.pbix` in Power BI Desktop.
4. Point the data source at your database (Transform data > Source) and click Refresh.

## Possible next steps

- Predict which customers are likely to cancel, using tenure, plan, payment failures and usage as inputs, with a clear definition of churn and a time-based test set.
- Record the offer presented, so offer acceptance can be measured.
- Add year-over-year comparisons with a marked date table.

## Tech stack

SQL (views, aggregation, reconciliation) · Power BI (DAX, Import mode, tooltips, conditional formatting) · Python (planned, for churn prediction)

## Author

**Ochwo Edrian Jude**
<!-- Add your preferred contact link, such as LinkedIn or your portfolio. -->
