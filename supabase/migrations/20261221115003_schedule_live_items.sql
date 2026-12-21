select cron.schedule('kc-accounting-catalogue','0 19 * * *','select kc_catalogue.run_daily()');
