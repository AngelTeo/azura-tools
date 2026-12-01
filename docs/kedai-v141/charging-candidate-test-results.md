# Charging catalogue candidate — source-level checks

Candidate commit: 9361a9f6b253adbd748bdf74643dbc87cb435eda
Base main blob: efa430e0ba5874dace23f8b0bb38bbabbcd2c9c3
Candidate blob: 00b1095abd8d1837de19582adab7f56986c86465

PASS complete candidate HTML inline JavaScript syntax
PASS CABLE retains two original fake IDs
PASS legacy CHARGER keeps both existing spec choices
PASS legacy stays available before real pair
PASS three groups each contain exactly two variants
PASS old generic not a duplicate new-order item
PASS active old cart retained
PASS warehouse unfiltered retains old SKU
PASS empty set setup visible only in management
PASS setup names exact
PASS old generic remains in management
PASS six independent real fake IDs, not placeholders
PASS fixed variants do not require redundant second spec
PASS set legacy fallback uses phone-end specs
PASS two set cards show distinct IDs and selected tick
PASS duplicate actual variants retained in management for resolution
PASS unrelated garment and ordinary item intact
PASS warehouse, accounting and history source functions unchanged (line comparison)
PASS main blob still pinned v141

19/19 checks passed. Fake catalogue records; extracted JS plus syntax parse of full inline scripts. No real browser or Supabase test, catalogue item creation, photo upload, deployment, or production data write.

## Before release
Use existing Owner catalogue setup flow to verify/create only missing real SKU records: CHARGER USB-A, CHARGER TYPE-C, CHARGER SET MICRO USB, CHARGER SET TYPE-C. Check both existing cable IDs and old generic charger requests, stock and photos. Do not assign the old unspecified SKU to either new variant or migrate historical transactions. Use actual verified black charger/cable reference photos matching each connector, not generic or mislabeled photos. Do not activate new groups until both specifications and images are verified. No fixed prices or stock quantities assumed. New variant IDs are distinct and use the existing purchase/stock/delivery/salary pathways. Existing generic SKU remains available in original warehouse and management routes. If old cart exists, retain it until submitted/cleared. No guarantee of stock migration or cross-device browser testing. Previous UBAT and DELIVERY patches are not merged into this candidate; review and merge separately before final acceptance. Do not merge to main without combined isolated browser and cloud verification.
