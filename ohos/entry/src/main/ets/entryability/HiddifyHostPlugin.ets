import { bundleManager, common, Want } from '@kit.AbilityKit'
import { fileIo, picker } from '@kit.CoreFileKit'
import { window } from '@kit.ArkUI'
import { BusinessError } from '@kit.BasicServicesKit'
import { systemShare } from '@kit.ShareKit'
import { scanBarcode, scanCore } from '@kit.ScanKit'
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

  private async selectDocument(jsonOnly: boolean): Promise<Map<string, Object> | null> {
    const options = new picker.DocumentSelectOptions()
    options.maxSelectNumber = 1
    if (jsonOnly) {
      options.fileSuffixFilters = ['.json']
    }
    const uris = await new picker.DocumentViewPicker(this.context).select(options)
    if (uris.length === 0) {
      return null
    }
    const file = await fileIo.open(uris[0], fileIo.OpenMode.READ_ONLY)
    try {
      const size = (await fileIo.stat(file.fd)).size
      // Bound the allocation before copying the file through the Flutter channel.
      if (size <= 0 || size > 64 * 1024 * 1024) {
        throw new Error('Invalid document size')
      }
      const buffer = new ArrayBuffer(size)
      if (await fileIo.read(file.fd, buffer) !== size) {
        throw new Error('Incomplete document')
      }
      const data = new Map<string, Object>()
      data.set('name', file.name)
      data.set('bytes', new Uint8Array(buffer))
      return data
    } finally {
      await fileIo.close(file)
    }
  }

  private async saveDocument(name: string, bytes: Uint8Array): Promise<string | null> {
    const options = new picker.DocumentSaveOptions()
    options.newFileNames = [name]
    const uris = await new picker.DocumentViewPicker(this.context).save(options)
    if (uris.length === 0) {
      return null
    }
    const file = await fileIo.open(uris[0], fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC)
    try {
      if (await fileIo.write(file.fd, bytes.buffer) !== bytes.byteLength) {
        throw new Error('Incomplete write')
      }
      return uris[0]
    } finally {
      await fileIo.close(file)
    }
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'share_text') {
      const record: systemShare.SharedRecord = {
        utd: 'general.plain-text',
        content: call.argument('text') as string
      }
      const options: systemShare.ShareControllerOptions = {}
      const controller = new systemShare.ShareController(new systemShare.SharedData(record))
      controller.show(this.context, options)
        .then(() => result.success(null))
        .catch(() => result.error('SHARE_TEXT', 'Could not open the share sheet.', null))
      return
    }
    if (call.method === 'select_document') {
      this.selectDocument(call.argument('jsonOnly') as boolean)
        .then((data) => result.success(data))
        .catch(() => result.error('DOCUMENT_READ', 'Could not read the selected file.', null))
      return
    }
    if (call.method === 'save_document') {
      this.saveDocument(call.argument('name') as string, call.argument('bytes') as Uint8Array)
        .then((uri) => result.success(uri))
        .catch(() => result.error('DOCUMENT_WRITE', 'Could not save the file.', null))
      return
    }
    if (call.method === 'open_web_link') {
      const url = call.argument('url') as string
      if (typeof url !== 'string' || !/^https?:\/\/[^/?#\s]+/i.test(url)) {
        result.error('INVALID_WEB_LINK', 'Expected an HTTP or HTTPS URL.', null)
        return
      }
      this.openWebLink(url, result)
      return
    }
    if (call.method === 'scan_qr') {
      this.scanQr(result)
      return
    }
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

  private async openWebLink(url: string, result: MethodResult): Promise<void> {
    try {
      await this.context.openLink(url)
    } catch (error) {
      result.error('OPEN_WEB_LINK_FAILED', 'Could not open the web link.', (error as BusinessError).code)
      return
    }
    result.success(true)
  }

  private async scanQr(result: MethodResult): Promise<void> {
    const options: scanBarcode.ScanOptions = {
      scanTypes: [scanCore.ScanType.QR_CODE],
      enableAlbum: true,
      enableMultiMode: false,
    }
    let scan: scanBarcode.ScanResult
    try {
      scan = await scanBarcode.startScanForResult(this.context, options)
    } catch (error) {
      const code = (error as BusinessError).code
      if (code === 1000500002) {
        result.success(null)
      } else {
        result.error('QR_SCAN_FAILED', 'HarmonyOS Scan Kit failed.', code)
      }
      return
    }
    result.success(scan.originalValue)
  }
}
