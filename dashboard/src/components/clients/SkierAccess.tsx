import { useEffect, useRef, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { QRCodeCanvas } from 'qrcode.react'
import { HttpError, request } from '@/api/http'
import { clientsApi, type ClientRecord } from '@/api/clients'

type User = { username: string; active: boolean; roles: {name:string}[]; euds: {last_status:string}[] }
type Invite = { success:boolean; sub:string; exp:number; max:number; disabled:boolean; total_uses:number; qr_string:string }
const options = {cache:'no-store', redirect:'error'} as const
const now = () => Math.floor(Date.now()/1000)
const endpoint = '/api/atak_qr_string'
const path = (name:string) => endpoint+'?username='+encodeURIComponent(name)

async function accounts() {
  const users = await request<User[]>('/api/users/all',options)
  return users.map(u => ({
    name:u.username, active:u.active, standard:u.roles.length===1 && u.roles[0].name==='user',
    registered:u.euds.length>0, connected:u.euds.some(d=>d.last_status==='Connected'),
    offline:u.euds.every(d=>d.last_status==='Disconnected'),
  }))
}
type Accounts = Awaited<ReturnType<typeof accounts>>
export function useAccounts() {
  return useQuery({queryKey:['skier-accounts'],queryFn:accounts,refetchInterval:15000,retry:false})
}

function lookup(users:Accounts, name:string) {
  const matches = users.filter(u=>u.name.toLowerCase()===name.toLowerCase())
  if (!/^[a-zA-Z0-9_.-]{2,64}$/.test(name) || /^(administrator|admin|opentakserver|federation)$/i.test(name)
      || matches.length>1 || matches.some(u=>!u.standard || u.name!==name)) return null
  return matches[0] as Accounts[number] | undefined
}

export function status(c:ClientRecord, users?:Accounts) {
  const u = users && lookup(users,c.callsign)
  if (u===null) return 'Check account'
  if (u && !u.active) return 'Disabled'
  if (c.cert_expires_at && Date.parse(c.cert_expires_at)<Date.now()) return 'Cert expired'
  if (u?.registered || c.has_enrolled) return 'Enrolled'
  return users ? 'Not enrolled' : 'Unverified'
}

async function read(name:string) {
  try {
    const qr = await request<Invite>(path(name),options)
    if (!qr.success || qr.sub!==name || qr.disabled || !Number.isSafeInteger(qr.total_uses) || qr.total_uses<0) throw Error()
    return qr
  } catch(e) {
    if (e instanceof HttpError && e.status===404) return null
    throw e
  }
}
async function post<T extends {success:boolean}>(url:string, body:object) {
  const result = await request<T>(url,{...options,method:'POST',body:JSON.stringify(body)})
  if (!result.success) throw Error()
  return result
}

async function issue(username:string) {
  const old = await read(username)
  const used = old?.total_uses ?? 0 // OTS retains the redemption count on reissue.
  const exp = now()+600
  const result = await post<Invite>(endpoint,{username,nbf:now()-30,exp,max:used+1})
  const saved = await read(username)
  if (!saved || saved.total_uses!==used || saved.qr_string!==result.qr_string ||
      saved.qr_string===old?.qr_string) throw Error()
  const checked = parseInvite(saved.qr_string)
  if (checked.user!==username || checked.expires!==exp || checked.limit!==used+1) throw Error()
  return saved
}

function parseInvite(raw:string) {
  const uri = new URL(raw)
  const q = uri.searchParams
  const token = q.get('token') || ''
  const user = q.get('username') || ''
  if (uri.protocol !== 'tak:' || uri.host !== 'com.atakmap.app' || uri.pathname !== '/enroll'
      || uri.username || uri.password || uri.hash || Array.from(q.toString().split("&")).length !== 3
      || q.get('host') !== location.hostname + ':8089'
      || !/^[a-zA-Z0-9_.-]{2,64}$/.test(user)
      || !/^[\w-]+\.[\w-]+\.[\w-]+$/.test(token)) throw Error()
  // Display checks only. OpenTAKServer authenticates the signed token at enrolment.
  const payload = JSON.parse(atob(token.split('.')[1].replace(/-/g,'+').replace(/_/g,'/')))
  if (payload.sub !== user || payload.aud !== 'OpenTAKServer' ||
      !Number.isSafeInteger(payload.exp) || payload.exp <= now() || payload.exp > now()+660 ||
      !Number.isSafeInteger(payload.max) || payload.max < 1) throw Error()
  return {user, token, expires:payload.exp, limit:payload.max}
}

export function SkierAccess({client}:{client:ClientRecord}) {
  const name = client.callsign
  const {data,isError,refetch} = useAccounts()
  const user = data && lookup(data,name)
  const canvas = useRef<HTMLCanvasElement>(null)
  const [code,setCode] = useState<Invite|null>(null)
  const [busy,setBusy] = useState(false)
  const [message,say] = useState('')
  const blocked = !data || isError || user===null || user?.active===false || location.protocol!=='https:'

  useEffect(()=>{
    if (!code) return
    let disposed = false
    function close(msg:string) {
      if (!disposed) { setCode(null); say(msg); void refetch() }
    }
    const timeout = setTimeout(()=>close('Code expired.'),Math.max(0,code.exp*1000-Date.now()))
    const timer = setInterval(async()=>{
      try {
        const saved = await read(name)
        if (!saved || saved.qr_string!==code.qr_string || saved.total_uses!==code.total_uses)
          close('Code used or cancelled. Check device status above.')
      } catch { close('Unable to verify code. It may still work until expiry.') }
    },5000)
    return ()=>{ disposed=true; clearTimeout(timeout); clearInterval(timer) }
  },[code,name,refetch])

  async function run(action:'issue'|'disable'|'cancel') {
    if (blocked || busy) return
    if (action==='disable' && !confirm('Disable '+name+' and cancel their code and invites? That phone can no longer see anyone. This cannot be undone, but you can invite them again with a new phone.')) return
    if (action==='issue' && user && !confirm('Issue a code for the existing account '+name+'? This replaces any unused code. Confirm this account belongs to this skier.')) return
    setBusy(true); say(''); setCode(null)
    try {
      const current = lookup(await accounts(),name)
      if (current===null || current?.active===false || Boolean(current)!==Boolean(user)) throw Error()
      if (action==='issue') {
        if (!current) {
          const password = Array.from(crypto.getRandomValues(new Uint8Array(24)),v=>v.toString(16).padStart(2,'0')).join('')
          await post('/api/user/add',{username:name,password,confirm_password:password,roles:['user']})
          if (!lookup(await accounts(),name)?.active) throw Error()
        }
        setCode(await issue(name))
      } else {
        if (!current) throw Error()
        const result = await request<{success:boolean}>(path(name),{...options,method:'DELETE'})
        if (!result.success || await read(name)) throw Error()
        if (action==='disable') {
          await clientsApi.cancelInvite(client.id)
          await post('/api/user/deactivate',{username:name})
        }
        say(action==='disable'?'Access disabled.':'Code cancelled.')
      }
    } catch { say('Could not verify the change. Refresh and check the server account before trying again.') }
    finally { setBusy(false); void refetch() }
  }
  function download() {
    if (!canvas.current || !code || code.exp<=now()) return
    const a = document.createElement('a')
    a.download = 'SkiTAK-'+name+'-'+code.exp+'.png'
    a.href = canvas.current.toDataURL('image/png')
    a.click()
  }
  return <div className="space-y-3 text-sm">
    <p>{status(client,isError?undefined:data)}
      {user?.registered && !isError && (user.connected?' · Connected':user.offline?' · Disconnected':' · Connection unknown')}</p>
    {client.cert_expires_at && <p>Recorded certificate expiry {new Date(client.cert_expires_at).toLocaleDateString()}</p>}
    {user?.active===false && <p>This phone is blocked. To let {client.display_name} join again, press Invite on the Teams page.</p>}
    {isError && <p>Sign in as administrator to verify device status.</p>}
    {!blocked && <div className="flex flex-wrap gap-3 items-center">
      <button className="rounded bg-accent px-3 py-2 text-white" disabled={busy} onClick={()=>run('issue')}>
        {busy?'Checking…':user?'Generate QR':'Create skier account & QR'}</button>
      {user && <button disabled={busy} onClick={()=>run('cancel')}>Cancel QR</button>}
      {user && <button className="text-red-400" disabled={busy} onClick={()=>run('disable')}>Disable access</button>}
    </div>}
    {message && <p role="status">{message}</p>}
    {code && !blocked && <div className="space-y-2">
      <p>Scan in TAK Aware · {name} · One use until {new Date(code.exp*1000).toLocaleTimeString()}</p>
      <QRCodeCanvas ref={canvas} size={900} level="M" marginSize={4} style={{width:'100%',maxWidth:320,height:'auto'}} value={code.qr_string}/>
      <p>Share privately with this skier only. The PNG grants access until the code is used or expires.</p>
      <button className="text-accent mr-4" onClick={download}>Download PNG</button>
      <button onClick={()=>{ setCode(null); say('Hidden. The code remains valid until used, cancelled or expired.') }}>Hide</button>
    </div>}
  </div>
}
