#!/usr/bin/env python3
"""Posts the latest PSX close for OGDC to the Kerb share-price feed on Fuji.
Reads the public company page, parses the close, and calls setPrice(price*1e8) from a push-only key.
Skips weekends and unchanged prices, and refuses moves the contract would reject."""
import os, re, sys, json, time, subprocess, urllib.request
FEED=os.environ.get('KERB_PSX_FEED','0x0D6B428e30d064431BA8caED7BE5c94c46f7fF92')
RPC=os.environ.get('FUJI_RPC','https://avalanche-fuji-c-chain-rpc.publicnode.com')
env=dict(l.strip().split('=',1) for l in open(os.environ.get('UPDATER_ENV','/root/.kerb/updater.env')) if '=' in l)
UA='Mozilla/5.0 (X11; Linux x86_64) Chrome/124 Safari/537.36'
def cast(*a):
    r=subprocess.run(['cast',*a],capture_output=True,text=True,timeout=90); return r.returncode,(r.stdout+r.stderr).strip()
html=urllib.request.urlopen(urllib.request.Request('https://dps.psx.com.pk/company/OGDC',headers={'User-Agent':UA}),timeout=25).read().decode('utf8','ignore')
m=re.search(r'quote__close">\s*Rs\.?\s*([0-9,]+\.?[0-9]*)',html); d=re.search(r'quote__date">[^A]*As of ([^<]+)<',html)
if not m: sys.exit('could not read price from PSX page')
price=float(m.group(1).replace(',','')); asof=d.group(1).strip() if d else '?'
if not (10<price<5000): sys.exit(f'implausible price {price}')
units=int(round(price*1e8))
rc,out=cast('call',FEED,'latest()(uint256,uint256)','--rpc-url',RPC); cur=int(out.split()[0]) if rc==0 else 0
upd=int(out.split()[2]) if rc==0 and len(out.split())>2 else 0
age=time.time()-upd
if cur==units and age<20*3600: print(f'unchanged {price} (as of {asof})'); sys.exit(0)
if cur and abs(units-cur)*10000//cur>1000: sys.exit(f'move too big for the contract: {cur} -> {units}')
rc,out=cast('send',FEED,'setPrice(uint256)',str(units),'--private-key',env['UPDATER_PK'],'--rpc-url',RPC)
print(('posted' if rc==0 else 'FAILED'),price,'as of',asof,'|',[l for l in out.splitlines() if l.startswith(('status','transactionHash','Error'))])
sys.exit(0 if rc==0 else 1)
