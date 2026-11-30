-- Add foreign key to dim_customers references dim_campaigns(campaign_id) --
ALTER TABLE dim_customers ADD CONSTRAINT fk_cust_camp FOREIGN KEY (campaign_id) REFERENCES dim_campaigns(campaign_id);
