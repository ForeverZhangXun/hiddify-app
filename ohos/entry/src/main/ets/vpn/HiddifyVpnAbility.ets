import { Want, common } from '@kit.AbilityKit'
import { fileIo } from '@kit.CoreFileKit'
import { connection, vpnExtension, VpnExtensionAbility } from '@kit.NetworkKit'
import { hilog } from '@kit.PerformanceAnalysisKit'
import native from 'libhiddify_vpn_bridge.so'

interface Prefix { address: string; length: number }
interface TunRequest {
  id: number
  addresses: Prefix[]
  routes: Prefix[]
  dns: string[]
  mtu: number
  include: string[]
  exclude: string[]
}
const tag = 'HiddifyVPN'
const domain = 0x0178

interface VpnStatus {
  state: string
  certificate?: string
  message?: string
}

function link(p: Prefix): connection.LinkAddress {
  return {
    address: { address: p.address, family: p.address.includes(':') ? 2 : 1 },
    prefixLength: p.length,
  }
}

function config(request: TunRequest): vpnExtension.VpnConfig {
  const routes: connection.RouteInfo[] = request.routes.map((p: Prefix): connection.RouteInfo => {
    const destination = link(p)
    return {
      interface: 'vpn-tun',
      destination: destination,
      gateway: { address: '', family: destination.address.family },
      hasGateway: false,
      isDefaultRoute: p.length === 0,
    }
  })
  const result: vpnExtension.VpnConfig = {
    addresses: request.addresses.map((p: Prefix): connection.LinkAddress => link(p)),
    routes: routes,
    dnsAddresses: request.dns,
    mtu: request.mtu,
    isIPv4Accepted: true,
    isIPv6Accepted: true,
  }
  if (request.include.length > 0) result.trustedApplications = request.include
  if (request.exclude.length > 0) result.blockedApplications = request.exclude
  return result
}

export default class HiddifyVpnAbility extends VpnExtensionAbility {
  private connection?: vpnExtension.VpnConnection
  private timer: number = -1
  private statusPath: string = ''
  private destroyed: boolean = false
  private tunCreated: boolean = false
  private creatingTun: boolean = false
  private initialized: boolean = false
  private boot?: Promise<void>

  onCreate(want: Want): void {
    this.boot = this.start(want)
  }

  private async start(want: Want): Promise<void> {
    const session = want.parameters?.['hiddifySession']
    const client = want.parameters?.['hiddifyClient']
    const port = want.parameters?.['hiddifyPort']
    if (typeof session !== 'string' || !/^[a-f0-9]{32}$/.test(session) ||
        typeof client !== 'string' || client.length > 8192 ||
        !client.startsWith('-----BEGIN CERTIFICATE-----') ||
        typeof port !== 'number' || !Number.isInteger(port) || port < 1024 || port > 65535) {
      hilog.warn(domain, tag, 'VPN extension started without a valid session')
      return
    }
    const ctx = this.context as common.Context
    // The UI and extension have separate ability contexts. Use the application
    // context for the control handshake in both processes.
    const app = ctx.getApplicationContext()
    this.statusPath = app.filesDir + '/vpn-control/' + session + '.json'
    try {
      this.writeStatus({ state: 'core-start' })
      this.connection = vpnExtension.createVpnConnection(this.context)
      // The platform's process-wide protect callback can stall before a VPN
      // exists. Native startup instead verifies the public NetworkKit socket
      // binding; the same mandatory binding protects every outbound socket.
      const failure = await native.start(ctx.filesDir, app.filesDir + '/vpn-core', ctx.cacheDir, client, port)
      if (failure.length > 0) throw new Error(failure)
      this.initialized = true
      if (this.destroyed) return
      const server = native.certificate()
      if (!server.startsWith('-----BEGIN CERTIFICATE-----')) throw new Error('VPN control certificate unavailable.')
      this.writeStatus({ state: 'ready', certificate: server })
      this.timer = setInterval((): void => { this.processTun() }, 60)
    } catch (error) {
      const message = (error instanceof Error) ? error.message : 'HarmonyOS could not initialize VPN.'
      this.writeStatus({ state: 'error', message: message })
      await this.release()
    }
  }

  private async processTun(): Promise<void> {
    if (this.destroyed || this.creatingTun || !this.connection) return
    if (native.failed()) {
      this.writeStatus({ state: 'error', message: 'The VPN core stopped.' })
      await this.release()
      return
    }
    const json = native.takeTunRequest()
    if (!json) return
    const request = JSON.parse(json) as TunRequest
    this.creatingTun = true
    const vpn = this.connection
    try {
      // A replacement TUN uses a system stop/start, not a concurrent create.
      if (this.tunCreated) throw new Error('Restart the VPN to replace its network interface.')
      this.writeStatus({ state: 'tun-create' })
      const fd = await vpn.create(config(request))
      if (fd <= 0) throw new Error('The system did not provide a VPN interface.')
      if (this.destroyed || !native.answerTun(request.id, fd)) {
        await vpn.destroy().catch((): void => {})
        return
      }
      this.tunCreated = true
      this.writeStatus({ state: 'tun' })
    } catch (error) {
      native.answerTun(request.id, -1)
      const message = (error instanceof Error) ? error.message : 'HarmonyOS could not create the VPN interface.'
      this.writeStatus({ state: 'error', message: message })
    } finally {
      this.creatingTun = false
    }
  }

  private writeStatus(status: VpnStatus): void {
    if (!this.statusPath) return
    hilog.info(domain, tag, 'VPN stage: %{public}s', status.state)
    try {
      const temp = this.statusPath + '.tmp'
      const f = fileIo.openSync(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY)
      try {
        fileIo.writeSync(f.fd, JSON.stringify(status))
      } finally {
        fileIo.closeSync(f)
      }
      fileIo.renameSync(temp, this.statusPath)
    } catch (_) {
      hilog.error(domain, tag, 'Could not write VPN stage in the app sandbox')
    }
  }

  private async release(): Promise<void> {
    if (this.timer >= 0) clearInterval(this.timer)
    this.timer = -1
    const vpn = this.connection
    this.connection = undefined
    if (this.initialized) {
      this.initialized = false
      await native.stop().catch((): void => {})
    }
    if (vpn) await vpn.destroy().catch((): void => {})
  }

  onDestroy(): void {
    this.destroyed = true
    this.writeStatus({ state: 'stopped' })
    this.boot?.then(() => this.release()).catch((): void => {})
  }
}
