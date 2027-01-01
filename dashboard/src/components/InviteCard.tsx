import { useState } from 'react'
import { QRCodeSVG } from 'qrcode.react'

/** An invite link, ready to scan or to send with the phone's own share menu. */
export function InviteCard({ title, note, team, url, onCancel, onClose }: {
  title: string
  note: string
  team: string
  url: string
  onCancel?: () => void
  onClose: () => void
}) {
  const [copied, setCopied] = useState<boolean | null>(null)
  // One text, because some apps drop the text when they are given a link as well
  const message =
    `Join ${team} on SkiTAK. Install the SkiTAK app first (look for an email from TestFlight), ` +
    `then tap this link on your iPhone within 24 hours. It's only for you and works once.\n${url}`

  return (
    <div
      role="group"
      aria-label={title}
      className="bg-accent/10 border border-accent/30 rounded-lg p-3 text-xs flex flex-wrap gap-4"
    >
      {/* On a phone, sharing comes first: nobody scans the screen they hold */}
      <div className="order-last sm:order-first bg-white rounded-lg p-2 w-fit h-fit">
        <QRCodeSVG value={url} size={132} />
      </div>
      <div className="basis-full sm:basis-48 flex-1 min-w-0 space-y-2">
        <p className="text-accent font-medium text-sm">{title}</p>
        <p className="text-gray-300">Works once, within 24 hours. {note}</p>
        <p className="text-gray-500 break-all select-all">{url}</p>
        <div className="flex flex-wrap items-center gap-x-4 gap-y-2">
          {'share' in navigator && (
            <button
              // Closing the share menu without choosing an app is not a fault
              onClick={() => navigator.share({ text: message }).catch(() => {})}
              className="bg-accent hover:bg-blue-500 rounded-lg px-4 py-1.5 text-sm font-medium"
            >
              Share
            </button>
          )}
          <button
            onClick={() =>
              navigator.clipboard.writeText(url).then(() => setCopied(true), () => setCopied(false))
            }
            className="text-accent hover:text-blue-300 py-1.5"
          >
            {copied ? 'Copied' : copied === false ? 'Copy the link above' : 'Copy link'}
          </button>
          {onCancel && (
            <button onClick={onCancel} className="text-accent-red hover:text-red-300 py-1.5">
              Cancel invite
            </button>
          )}
          <button onClick={onClose} className="text-gray-400 hover:text-white py-1.5">
            Close
          </button>
        </div>
      </div>
    </div>
  )
}
