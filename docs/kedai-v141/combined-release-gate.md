# Combined candidate release gate

Candidate HTML commit d446ce2f88fa2a99b288dac86a6be3915845b56e, blob b4374caf3a0c4fa843737ac85b70963f792dff16.

PASS combined full HTML inline JS syntax
PASS three charging groups with six independent fake SKU IDs
PASS old generic and catalogue setup preserved before provisioning
PASS response lost leaves original payload persisted
PASS fresh VM retry original payload and one ledger row
PASS next identical legitimate expense uses distinct ID
PASS direct purchase has both edit and return
PASS salary protected blocks return
PASS warehouse and submitted delivery do not show direct actions
PASS production main unchanged

10/10 combined source checks passed. Previously separate tests re-run locally: UBAT catalogue 10/10, UBAT retry 18/18, Delivery 20/20. Charging candidate previously 19/19. These are source checks with fake data, not cloud acceptance. The medical and Delivery helper byte lengths/FNV-1a match prior tested artifacts (9502/69912ba9 and 3801/45d10bb8); catalogue block matches 5640/32d92565 after normalizing the two intended charging-specific changes. HISTORY home route unchanged. No production write.

Release blockers: actual Chromium navigation failed with ERR_BLOCKED_BY_ADMINISTRATOR; full application browser and isolated cloud transaction acceptance not completed. UBAT recovery for a definitive rejection still requires safe reconciliation, not blind abandonment; same-browser storage only. Read-only production catalogue confirms UBAT root visible and manager-only, both CABLE variants present, generic CHARGER present, new CHARGER USB-A, CHARGER TYPE-C, CHARGER SET MICRO USB and CHARGER SET TYPE-C absent; verified photos not uploaded. Do not deploy candidate as finished. ROKOK dual-unit conversion NOT included. The existing stock reservation code treats quantity as one unit and needs separate frontend/backend changes and test evidence; no alteration to real stock, payment or payroll. Main stays v141. No deployment.
