-- =============================================================================
-- 02_data_quality_checks_postgres.sql   (PostgreSQL 13+)
-- Every check returns: category | check_name | observed | expected | status
--   expected = 0     -> PASS when observed = 0, otherwise FAIL
--   expected IS NULL -> INFO (a number worth knowing, not a pass/fail test)
--
-- Assumed load types: *_date / month_start columns as DATE, and
-- fact_support_tickets.created_at and resolved_at as TEXT (resolved_at is corrupted).
-- =============================================================================

CREATE OR REPLACE VIEW dq_results AS

-- ---------- 1. KEY UNIQUENESS ----------------------------------------------
SELECT 'PK dim_customers.customer_id unique' AS check_name,
       COUNT(*) - COUNT(DISTINCT customer_id) AS observed,
       0 AS expected,
       'Primary key' AS category
FROM dim_customers
UNION ALL
SELECT 'Grain fact_account_month (month_start, customer_id) unique',
       COUNT(*) - COUNT(DISTINCT (month_start, customer_id)), 0, 'Primary key'
FROM fact_account_month
UNION ALL
SELECT 'PK fact_cancellations.cancellation_id unique',
       COUNT(*) - COUNT(DISTINCT cancellation_id), 0, 'Primary key'
FROM fact_cancellations
UNION ALL
SELECT 'PK fact_invoices.invoice_id unique',
       COUNT(*) - COUNT(DISTINCT invoice_id), 0, 'Primary key'
FROM fact_invoices
UNION ALL
SELECT 'PK fact_support_tickets.ticket_id unique',
       COUNT(*) - COUNT(DISTINCT ticket_id), 0, 'Primary key'
FROM fact_support_tickets

-- ---------- 2. ORPHAN FOREIGN KEYS -------------------------------------------
UNION ALL
SELECT 'Orphan: fact_account_month -> dim_customers', COUNT(*), 0, 'Referential'
FROM fact_account_month f
LEFT JOIN dim_customers c ON c.customer_id = f.customer_id
WHERE c.customer_id IS NULL
UNION ALL
SELECT 'Orphan: fact_cancellations -> dim_customers', COUNT(*), 0, 'Referential'
FROM fact_cancellations f
LEFT JOIN dim_customers c ON c.customer_id = f.customer_id
WHERE c.customer_id IS NULL
UNION ALL
SELECT 'Orphan: fact_invoices -> dim_customers', COUNT(*), 0, 'Referential'
FROM fact_invoices f
LEFT JOIN dim_customers c ON c.customer_id = f.customer_id
WHERE c.customer_id IS NULL
UNION ALL
SELECT 'Orphan: fact_support_tickets -> dim_customers', COUNT(*), 0, 'Referential'
FROM fact_support_tickets f
LEFT JOIN dim_customers c ON c.customer_id = f.customer_id
WHERE c.customer_id IS NULL
UNION ALL
SELECT 'Orphan: fact_nps_surveys -> dim_customers', COUNT(*), 0, 'Referential'
FROM fact_nps_surveys f
LEFT JOIN dim_customers c ON c.customer_id = f.customer_id
WHERE c.customer_id IS NULL
UNION ALL
SELECT 'Orphan: dim_customers.campaign_id -> dim_campaigns (non-null only)', COUNT(*), 0, 'Referential'
FROM dim_customers c
LEFT JOIN dim_campaigns p ON p.campaign_id = c.campaign_id
WHERE c.campaign_id IS NOT NULL AND p.campaign_id IS NULL
UNION ALL
-- KNOWN QUIRK: 'Pooled' is not a row in dim_csm, so an INNER JOIN silently drops
-- ~61% of account-months. This check proves 'Pooled' is the ONLY unmatched value.
SELECT 'KNOWN: csm_id missing from dim_csm that is NOT Pooled',
       COUNT(*) FILTER (WHERE m.csm_id IS NULL AND f.csm_id <> 'Pooled'), 0, 'Referential'
FROM fact_account_month f
LEFT JOIN dim_csm m ON m.csm_id = f.csm_id
UNION ALL
SELECT 'INFO: account-months on Pooled coverage (lost by an INNER JOIN to dim_csm)',
       COUNT(*) FILTER (WHERE m.csm_id IS NULL), NULL, 'Info'
FROM fact_account_month f
LEFT JOIN dim_csm m ON m.csm_id = f.csm_id
UNION ALL
SELECT 'INFO: customers with no campaign (NULL campaign_id)',
       COUNT(*) FILTER (WHERE campaign_id IS NULL), NULL, 'Info'
FROM dim_customers

-- ---------- 3. INTERNAL CONSISTENCY / BUSINESS RULES ------------------------
UNION ALL
SELECT 'MRR bridge reconciles per account-month (|diff| > 0.02)',
       COUNT(*), 0, 'Consistency'
FROM fact_account_month
WHERE ABS(closing_mrr - (opening_mrr + new_mrr + reactivation_mrr + expansion_mrr
                         + contraction_mrr + price_change_mrr - churned_mrr)) > 0.02
UNION ALL
SELECT 'Opening MRR = prior month closing MRR (per customer)',
       COUNT(*), 0, 'Consistency'
FROM (SELECT opening_mrr,
             LAG(closing_mrr) OVER (PARTITION BY customer_id ORDER BY month_start) AS prev_close
      FROM fact_account_month) t
WHERE prev_close IS NOT NULL AND ABS(opening_mrr - prev_close) > 0.02
UNION ALL
SELECT 'Sign anomaly: "Flat" rows with positive contraction / negative expansion',
       COUNT(*), 0, 'Consistency'
FROM fact_account_month
WHERE movement_type = 'Flat' AND (contraction_mrr > 0 OR expansion_mrr < 0)
UNION ALL
-- QUALIFY is not available in Postgres: rank in a subquery, filter in the outer query
SELECT 'dim_customers.current_mrr_usd = latest closing_mrr (|diff| > 0.02)',
       COUNT(*), 0, 'Consistency'
FROM dim_customers c
JOIN (SELECT customer_id, closing_mrr
      FROM (SELECT customer_id, closing_mrr,
                   ROW_NUMBER() OVER (PARTITION BY customer_id ORDER BY month_start DESC) AS rn
            FROM fact_account_month) ranked
      WHERE rn = 1) l ON l.customer_id = c.customer_id
WHERE ABS(c.current_mrr_usd - l.closing_mrr) > 0.02
UNION ALL
SELECT 'Churn rows in fact_account_month without a matching cancellation',
       COUNT(*), 0, 'Consistency'
FROM fact_account_month f
WHERE f.movement_type = 'Churn'
  AND NOT EXISTS (SELECT 1 FROM fact_cancellations c
                  WHERE c.customer_id = f.customer_id
                    AND c.outcome = 'Churned'
                    AND DATE_TRUNC('month', c.request_date) <= f.month_start)
UNION ALL
SELECT 'New-customer count: marketing sheet vs dim_customers (should match)',
       ABS((SELECT SUM(new_customers) FROM fact_marketing_monthly)
         - (SELECT COUNT(*) FROM dim_customers)),
       0, 'Consistency'
UNION ALL
SELECT 'Customers whose signup_date is outside their campaign window',
       COUNT(*), 0, 'Consistency'
FROM dim_customers c
JOIN dim_campaigns p ON p.campaign_id = c.campaign_id
WHERE c.signup_date NOT BETWEEN p.start_date AND p.end_date

-- ---------- 4. NULLS & TYPE PROBLEMS ----------------------------------------
UNION ALL
SELECT 'INFO: customers with NULL days_to_first_value (never reached value)',
       COUNT(*) FILTER (WHERE days_to_first_value IS NULL), NULL, 'Nulls'
FROM dim_customers
UNION ALL
SELECT 'INFO: churned customers with NULL current_plan (expected: plan only for active)',
       COUNT(*) FILTER (WHERE current_plan IS NULL AND current_status = 'Churned'), NULL, 'Nulls'
FROM dim_customers
UNION ALL
-- Works whether the column was loaded as TEXT ('1/2/2022 0:00') or as a timestamp
-- ('2022-01-02 00:00:00+00'): cast to text, then accept either shape.
SELECT 'TYPE: ticket created_at is not a recognisable date-time',
       COUNT(*) FILTER (WHERE created_at IS NULL
                           OR created_at::text !~ '^(\d{1,2}/\d{1,2}/\d{4}|\d{4}-\d{2}-\d{2}) \d{1,2}:\d{2}'),
       0, 'Type'
FROM fact_support_tickets
UNION ALL
-- resolved_at was corrupted upstream (time fragments such as '46:09.3').
-- Use resolution_hours instead and never rely on resolved_at.
SELECT 'TYPE: ticket resolved_at is not a recognisable date-time (use resolution_hours)',
       COUNT(*) FILTER (WHERE resolved_at IS NOT NULL
                          AND resolved_at::text !~ '^(\d{1,2}/\d{1,2}/\d{4}|\d{4}-\d{2}-\d{2}) \d{1,2}:\d{2}'),
       0, 'Type'
FROM fact_support_tickets

-- ---------- 5. COVERAGE WINDOWS (silent-bias guard) --------------------------
-- LESSON: created_at is TEXT, so MAX(created_at) sorts alphabetically and wrongly
-- returns '12/31/2025'. Always convert to a date before aggregating.
UNION ALL
SELECT 'Ticket coverage ends within 31 days of account-month coverage',
       (((SELECT MAX(month_start) FROM fact_account_month)
         - MAX(created_at::timestamp)::DATE) > 31)::INT,   -- ::timestamp works for text (MDY) and timestamptz
       0, 'Coverage'
FROM fact_support_tickets
UNION ALL
SELECT 'NPS survey coverage ends within 62 days of account-month coverage',
       (((SELECT MAX(month_start) FROM fact_account_month) - MAX(survey_date)) > 62)::INT,
       0, 'Coverage'
FROM fact_nps_surveys;


-- Summary: failures first, then by category
CREATE OR REPLACE VIEW dq_summary AS
SELECT category, check_name, observed, expected,
       CASE WHEN expected IS NULL THEN 'INFO'
            WHEN observed = expected THEN 'PASS'
            ELSE 'FAIL' END AS status
FROM dq_results
ORDER BY CASE WHEN expected IS NOT NULL AND observed <> expected THEN 0 ELSE 1 END,
         category;

SELECT * FROM dq_summary;


--- Checking the sql view for accuracy ---
SELECT month_start, contraction_mrr_usd, expansion_mrr_usd, net_new_mrr_usd,
       closing_mrr_usd - opening_mrr_usd AS actual_change
FROM vw_exec_monthly_kpis
WHERE month_start = '2026-10-01';


SELECT month_start,
       opening_mrr_usd + net_new_mrr_usd - closing_mrr_usd AS bridge_gap
FROM vw_exec_monthly_kpis
WHERE ABS(opening_mrr_usd + net_new_mrr_usd - closing_mrr_usd) > 0.01
ORDER BY month_start;


SELECT month_start, customer_id, contraction_mrr
FROM vw_account_month_revenue
WHERE contraction_mrr > 0
ORDER BY month_start;

SELECT month_start, closing_mrr_usd, mom_mrr_growth_pct
FROM vw_exec_monthly_kpis
ORDER BY month_start
LIMIT 8;



--- Checking the sql view for accuracy ---
SELECT month_start, contraction_mrr_usd, expansion_mrr_usd, net_new_mrr_usd,
       closing_mrr_usd - opening_mrr_usd AS actual_change
FROM vw_exec_monthly_kpis
WHERE month_start = '2026-10-01';


SELECT month_start,
       opening_mrr_usd + net_new_mrr_usd - closing_mrr_usd AS bridge_gap
FROM vw_exec_monthly_kpis
WHERE ABS(opening_mrr_usd + net_new_mrr_usd - closing_mrr_usd) > 0.01
ORDER BY month_start;


SELECT month_start, customer_id, contraction_mrr
FROM vw_account_month_revenue
WHERE contraction_mrr > 0
ORDER BY month_start;

SELECT month_start, closing_mrr_usd, mom_mrr_growth_pct
FROM vw_exec_monthly_kpis
ORDER BY month_start
LIMIT 8;









