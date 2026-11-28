# Off-chain price pushers

Two small scripts keep the on-chain prices fresh. Both use one push-only `UPDATER` key (`UPDATER_PK` in a file you point `UPDATER_ENV` at). The key can only call `setPrice`. It cannot mint, pause or change a limit.

| Script | Pushes | Source | Schedule used on Fuji |
| --- | --- | --- | --- |
| `fx_feed.py` | USD/PKR to `PkrOracle` | open.er-api.com | every 6 hours |
| `psx_feed.py` | OGDC share price to `PsxFeed` | dps.psx.com.pk company page | every 30 minutes, weekdays 09:00-16:30 PKT |

The contracts still check every push: a move larger than the allowed step is rejected, and reads revert when the last push is too old.
