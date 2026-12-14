import { ComponentContent, UIContext } from '@kit.ArkUI'
import { pasteboard } from '@kit.BasicServicesKit'
import { MethodResult } from '@ohos/flutter_ohos'

interface PasteActions {
  onPaste: (authorized: boolean) => void
}

@Builder
function profilePasteContent(actions: PasteActions) {
  Column() {
    PasteButton({
      icon: PasteIconStyle.LINES,
      text: PasteDescription.PASTE,
      buttonType: ButtonType.Capsule,
    })
      .padding({ left: 24, right: 24, top: 12, bottom: 12 })
      .onClick((_event: ClickEvent, auth: PasteButtonOnClickResult) => {
        actions.onPaste(auth === PasteButtonOnClickResult.SUCCESS)
      })
  }
  .width('100%')
  .padding(24)
}

export async function showProfilePasteDialog(ui: UIContext, result: MethodResult, onClosed: () => void): Promise<void> {
  const prompt = ui.getPromptAction()
  let completed = false
  let reading = false
  const dialog = new ComponentContent(ui, wrapBuilder(profilePasteContent), {
    onPaste: async (authorized: boolean) => {
      if (reading || completed) return
      reading = true
      let text: string = ''
      let failed = !authorized
      if (authorized) {
        try {
          // Read directly inside the authorized tap; never request READ_PASTEBOARD
          // or send the clipboard to logs.
          const data = await pasteboard.getSystemPasteboard().getData()
          text = data.getPrimaryText() ?? ''
          if (!text.trim()) {
            const uri = data.getPrimaryUri() ?? ''
            if (/^https?:\/\//i.test(uri)) {
              text = uri
            } else if (data.getRecordCount() > 0 &&
              data.getPrimaryMimeType() === pasteboard.MIMETYPE_TEXT_HTML) {
              text = (await StyledString.fromHtml(data.getPrimaryHtml())).getString()
            }
          }
        } catch (_) {
          failed = true
        }
      }
      if (completed) return
      completed = true
      if (failed) result.error('PASTE_UNAVAILABLE', 'Could not read the clipboard.', null)
      else result.success(text)
      await prompt.closeCustomDialog(dialog).catch(() => {})
    },
  } as PasteActions)
  try {
    await prompt.openCustomDialog(dialog, {
      autoCancel: true,
      onDidDisappear: () => {
        if (!completed) {
          completed = true
          result.success(null)
        }
        dialog.dispose()
        onClosed()
      },
    })
  } catch (_) {
    if (!completed) {
      completed = true
      dialog.dispose()
      result.error('PASTE_UNAVAILABLE', 'Could not open the paste control.', null)
      onClosed()
    }
  }
}
