# Live item publication

KC Accounting is the source for newly published products. Existing unlinked shop listings are never adopted. The shop reads at 19:00 UTC. An empty list leaves the shop unchanged. The shop skips duplicate product codes. Never change a published code without reconciling its link first.

Only active sale products with a code, a positive price and explicit publication are eligible. Turning publication off or deactivating an item hides its linked listing at the next successful pull. Reactivating requires a separate publication step. Missing rows never remove products.

Leader imports require an owner session with MFA. Configure LEADER_SESSION_COOKIE and LEADER_CUSTOMER_CODE in the live Accounting Netlify functions environment. The nightly worker also needs the live SUPABASE_SERVICE_ROLE_KEY. It checks one category every two minutes from 16:00 to 18:58 UTC. Supplier availability expires after 36 hours and stays separate from local stock.

Generate the read credential in the shop Vault. Provision only its SHA-256 fingerprint in Accounting and the Accounting publishable key in shop Vault. Verify the read before scheduling. Review kc_catalogue.runs in the shop database for skips and stock conflicts. To pause, disable the kc-accounting-catalogue cron job. Revert the application release if necessary and preserve links and stock history.
