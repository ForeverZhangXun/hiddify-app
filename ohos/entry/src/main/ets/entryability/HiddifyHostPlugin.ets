import { bundleManager, common, Want } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'
import { vpnExtension } from '@kit.NetworkKit'
import { showProfilePasteDialog } from './ProfilePasteDialog'
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos'

/** First-party Stage APIs for startup; no Android/iOS plugin assumptions. */
export default class HiddifyHostPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null
  private filesDir: string = ''
  private cacheDir: string = ''

  private context: common.UIAbilityContext
  private pastePending: boolean = false

  constructor(context: common.UIAbilityContext) {
    this.context = context
  }

  getUniqueClassName(): string {
    return 'HiddifyHostPlugin'
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    const context = binding.getApplicationContext()
    this.filesDir = context.filesDir
    this.cacheDir = context.cacheDir
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'com.hiddify.app/platform')
    this.channel.setMethodCallHandler(this)
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null)
    this.channel = null
    this.filesDir = ''
    this.cacheDir = ''
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'vpn_control_dir') {
      result.success(this.context.getApplicationContext().filesDir + '/vpn-control')
      return
    }
    if (call.method === 'vpn_start' || call.method === 'vpn_stop') {
      const want: Want = { bundleName: this.context.abilityInfo.bundleName, abilityName: 'HiddifyVpnAbility' }
      if (call.method === 'vpn_start') {
        const session = call.argument('session') as string
        const client = call.argument('client') as string
        const port = call.argument('port') as number
        if (typeof session !== 'string' || !/^[a-f0-9]{32}$/.test(session) ||
            typeof client !== 'string' || client.length > 8192 ||
            !Number.isInteger(port) || port < 1024 || port > 65535) {
          result.error('VPN_ARGUMENT', 'Invalid VPN request.', null)
          return
        }
        want.parameters = { hiddifySession: session, hiddifyClient: client, hiddifyPort: port }
        vpnExtension.startVpnExtensionAbility(want)
          .then(() => result.success(null))
          .catch(() => result.error('VPN_START', 'HarmonyOS declined or could not start the VPN service.', null))
      } else {
        vpnExtension.stopVpnExtensionAbility(want)
          .then(() => result.success(null))
          .catch(() => result.error('VPN_STOP', 'HarmonyOS could not stop the VPN service.', null))
      }
      return
    }
    if (call.method === 'paste_profile') {
      if (this.pastePending) {
        result.success(null)
        return
      }
      this.pastePending = true
      window.getLastWindow(this.context).then((activeWindow: window.Window) => {
        // Reset the gate when the dialog actually returns, not when it opens.
        return showProfilePasteDialog(activeWindow.getUIContext(), result, () => { this.pastePending = false })
      }).catch(() => {
        this.pastePending = false
        result.error('PASTE_UNAVAILABLE', 'Could not open the paste control.', null)
      })
      return
    }
    if (call.method === 'get_paths') {
      const paths = new Map<string, string>()
      paths.set('base', this.filesDir)
      paths.set('working', this.filesDir)
      paths.set('temp', this.cacheDir)
      result.success(paths)
      return
    }
    if (call.method === 'get_app_info') {
      try {
        const bundle = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT)
        const info = new Map<string, string>()
        info.set('name', 'Hiddify')
        info.set('version', bundle.versionName)
        info.set('buildNumber', String(bundle.versionCode))
        result.success(info)
      } catch (_) {
        result.error('BUNDLE_INFO', 'Could not read the installed bundle version.', null)
      }
      return
    }
    result.notImplemented()
  }
}
