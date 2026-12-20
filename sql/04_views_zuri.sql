----- Executive and revenue analysis ------
----- this focuses on the revenue aspect ----
DROP VIEW IF EXISTS vw_account_month_revenue CASCADE;

CREATE VIEW vw_account_month_revenue AS
WITH ranked_plans AS (
	SELECT 
		dp."plan" AS plans,
		dp.price_version,
		dp.effective_from,
		dp.base_fee_usd,
		dp.included_seats,
		dp.per_extra_seat_usd,
		dp.max_seats_guidance,
		LEAD(dp.effective_from) OVER(
		PARTITION BY dp."plan"
		ORDER BY dp.effective_from) AS next_effective_from
	FROM dim_plans dp
)
SELECT 
	f.customer_id,
	f.month_start,
	f.movement_type,
	f.contract_type,
	f.billing_cycle,
	f.discount_pct,
	f.opening_mrr,
	f.new_mrr,
	f.reactivation_mrr,
	f.expansion_mrr,
	f.contraction_mrr,
	f.price_change_mrr,
	f.churned_mrr,
	f.closing_mrr,
	f.tenure_months,
	f.utilization_pct,
	f.feature_adoption_pct,
	f.health_score,
	f.csm_id,
	f.plan,
	f.seats,
	f.status,
	dc.team,
	dc.region_focus,
	dc.hire_date,
	dc.departure_date,
	rp.price_version,
    rp.effective_from AS plan_effective_from,
    rp.base_fee_usd,
    rp.included_seats,
    rp.per_extra_seat_usd,
    rp.max_seats_guidance
FROM fact_account_month f
LEFT JOIN dim_csm dc 
	ON f.csm_id = dc.csm_id
LEFT JOIN ranked_plans rp
	ON f."plan" = rp.plans
	AND f.month_start >= rp.effective_from 
	AND (rp.next_effective_from IS NULL OR f.month_start < rp.next_effective_from);


SELECT * FROM fact_account_month
WHERE contraction_mrr > 0;

SELECT * FROM fact_account_month
WHERE contraction_mrr < 0;

SELECT * FROM fact_account_month
WHERE churned_mrr < 0;

SELECT * FROM fact_account_month
WHERE price_change_mrr < 0;

-- =============================================================================
-- View:        vw_exec_monthly_kpis
-- Grain:       One row per calendar month (month_start)
-- Source:      vw_exec_monthly_mrr
-- Purpose:     Monthly executive SaaS revenue rollup powering headline KPI cards,
--              MRR bridge movements, MoM growth rates, ARR run rate, and Quick Ratio.
-- Sign Rule:   contraction_mrr_usd and churned_mrr_usd are stored as positive values
--              and subtracted in net_new_mrr_usd.
-- Important:   values in the contraction_mrr are recorded not just as positive but 
--				also negative.
-- =============================================================================
DROP VIEW IF EXISTS vw_exec_monthly_kpis CASCADE;


CREATE VIEW vw_exec_monthly_kpis AS
WITH monthly_base AS (
    SELECT
        month_start,
        SUM(opening_mrr)                          AS opening_mrr_usd,
        SUM(closing_mrr)                          AS closing_mrr_usd,
        SUM(COALESCE(new_mrr, 0))                 AS new_mrr_usd,
        SUM(COALESCE(reactivation_mrr, 0))        AS reactivation_mrr_usd,
        SUM(COALESCE(expansion_mrr, 0)
          + GREATEST(COALESCE(contraction_mrr, 0), 0)) AS expansion_mrr_usd,  -- positive "contraction" = real increase
        SUM(COALESCE(price_change_mrr, 0))        AS price_change_mrr_usd,
        SUM(ABS(LEAST(COALESCE(contraction_mrr, 0), 0))) AS contraction_mrr_usd,  -- true losses only, positive
        SUM(COALESCE(churned_mrr, 0))             AS churned_mrr_usd,

        SUM(COALESCE(new_mrr, 0) + COALESCE(reactivation_mrr, 0) + COALESCE(expansion_mrr, 0)
          + GREATEST(COALESCE(contraction_mrr, 0), 0)
          + GREATEST(COALESCE(price_change_mrr, 0), 0))      AS gross_added_mrr_usd,

        SUM(ABS(LEAST(COALESCE(contraction_mrr, 0), 0)) + COALESCE(churned_mrr, 0)
          + ABS(LEAST(COALESCE(price_change_mrr, 0), 0)))    AS gross_lost_mrr_usd,

        SUM(COALESCE(new_mrr, 0) + COALESCE(reactivation_mrr, 0) + COALESCE(expansion_mrr, 0)
          + COALESCE(price_change_mrr, 0) + COALESCE(contraction_mrr, 0)
          - COALESCE(churned_mrr, 0))                        AS net_new_mrr_usd
    FROM vw_account_month_revenue
    GROUP BY month_start
),
monthly_lags AS (
    SELECT
        *,
        LAG(closing_mrr_usd) OVER (ORDER BY month_start) AS prev_month_closing_mrr_usd,
        LAG(net_new_mrr_usd) OVER (ORDER BY month_start) AS prev_month_net_new_mrr_usd
    FROM monthly_base
)
SELECT
    month_start,
    opening_mrr_usd,
    closing_mrr_usd,
    prev_month_closing_mrr_usd,
    closing_mrr_usd - prev_month_closing_mrr_usd AS mom_mrr_variance_usd,
    ROUND(
        (closing_mrr_usd - prev_month_closing_mrr_usd)
        / NULLIF(prev_month_closing_mrr_usd, 0) * 100,
        2
    ) AS mom_mrr_growth_pct,
    closing_mrr_usd * 12 AS annualized_run_rate_usd,
    prev_month_closing_mrr_usd * 12 AS prior_month_arr_usd,
    new_mrr_usd,
    reactivation_mrr_usd,
    expansion_mrr_usd,
    price_change_mrr_usd,
    contraction_mrr_usd,
    churned_mrr_usd,
    gross_added_mrr_usd,
    gross_lost_mrr_usd,
    net_new_mrr_usd,
    prev_month_net_new_mrr_usd,
    net_new_mrr_usd - prev_month_net_new_mrr_usd AS net_new_mrr_acc_usd,
    ROUND(gross_added_mrr_usd / NULLIF(gross_lost_mrr_usd, 0), 2) AS saas_quick_ratio
FROM monthly_lags
ORDER BY month_start;

-- =============================================================================
-- View:        vw_churn_cancellations
-- Grain:       One row per cancellation request (cancellation_id)
-- Source:      fact_cancellations + dim_customers
-- Purpose:     Event-level cancellation, save-offer, and customer cohort view
--              powering Churn & Save-Playbook analysis in Power BI.
-- =============================================================================

DROP VIEW IF EXISTS vw_churn_cancellations CASCADE;

CREATE VIEW vw_churn_cancellations AS
SELECT 
    fc.cancellation_id,
    fc.customer_id,
    fc.request_date,
    DATE_TRUNC('month', fc.request_date)::date AS request_month,
    (fc.request_date - dc.signup_date) AS tenure_at_request_days,
    fc.churn_type,
    fc.reason_primary,
    fc.reason_secondary,
    fc.competitor_named,
    fc.request_channel,
    fc.outcome,
    fc.save_offer,
    fc.discount_pct,
    fc.mrr_at_risk_usd,
    CASE WHEN fc.outcome = 'Saved' THEN fc.mrr_at_risk_usd ELSE 0 END AS saved_mrr_usd,
    CASE WHEN fc.outcome <> 'Saved' THEN fc.mrr_at_risk_usd ELSE 0 END AS net_lost_mrr_usd,
    fc.exit_survey_completed,
    fc.exit_survey_score,
    dc.segment,
    dc.industry,
    dc.region,
    dc.country,
    dc.employee_count,
    dc.acquisition_channel,
    dc.signup_discount_pct,
    dc.initial_plan,
    dc.initial_contract_type,
    dc.initial_billing_cycle,
    dc.payment_method,
    dc.onboarding_completed,
    dc.days_to_first_value,
    dc.integrations_connected_90d,
    dc.signup_date,
    dc.churn_count,
    dc.reactivation_count,
    dc.lifetime_revenue_usd
FROM fact_cancellations fc
LEFT JOIN dim_customers dc
    ON fc.customer_id = dc.customer_id;




-- =============================================================================
-- View:        vw_retention_pricing_monthly
-- Grain:       month_start + plan + price_version + contract_type + billing_cycle
-- Source:      vw_account_month_revenue
-- Purpose:     Additive base totals for Power BI Retention, Expansion & Pricing
--              visuals. Ratios (NRR %, GRR %, Logo Churn %, ARPA, Discount %) are
--              computed dynamically via DAX measures in Power BI.
-- =============================================================================

DROP VIEW IF EXISTS vw_retention_pricing_monthly CASCADE;

CREATE VIEW vw_retention_pricing_monthly AS
SELECT
    month_start,
    plan,
    price_version,
    contract_type,
    billing_cycle,
    -- Account counts
    COUNT(DISTINCT CASE WHEN opening_mrr > 0 THEN customer_id END) AS opening_accounts,
    COUNT(DISTINCT CASE WHEN closing_mrr > 0 THEN customer_id END) AS closing_accounts,
    COUNT(DISTINCT CASE WHEN churned_mrr > 0 THEN customer_id END) AS churned_accounts,
    -- Additive dollar totals (sign-normalized to match vw_exec_monthly_kpis)
    SUM(COALESCE(opening_mrr, 0))                                              AS opening_mrr_usd,
    SUM(COALESCE(new_mrr, 0))                                                  AS new_mrr_usd,
    SUM(COALESCE(reactivation_mrr, 0))                                         AS reactivation_mrr_usd,
    SUM(COALESCE(expansion_mrr, 0) + GREATEST(COALESCE(contraction_mrr, 0), 0)) AS expansion_mrr_usd,
    SUM(COALESCE(price_change_mrr, 0))                                         AS price_change_mrr_usd,
    SUM(ABS(LEAST(COALESCE(contraction_mrr, 0), 0)))                           AS contraction_mrr_usd,
    SUM(COALESCE(churned_mrr, 0))                                              AS churned_mrr_usd,
    SUM(COALESCE(closing_mrr, 0))                                              AS closing_mrr_usd,
    -- Additive seat & list-pricing totals
    SUM(CASE WHEN closing_mrr > 0 THEN seats ELSE 0 END) AS total_active_seats,
    SUM(
        CASE
            WHEN closing_mrr > 0
            THEN base_fee_usd + GREATEST(seats - included_seats, 0) * per_extra_seat_usd
            ELSE 0
        END
    ) AS standard_list_mrr_usd,
    SUM(
        CASE
            WHEN closing_mrr > 0
            THEN (base_fee_usd + GREATEST(seats - included_seats, 0) * per_extra_seat_usd) - closing_mrr
            ELSE 0
        END
    ) AS discount_leakage_usd,
    SUM(CASE WHEN closing_mrr > 0 THEN discount_pct * closing_mrr ELSE 0 END) AS weighted_discount_numerator
FROM vw_account_month_revenue
GROUP BY
    month_start,
    plan,
    price_version,
    contract_type,
    billing_cycle;












