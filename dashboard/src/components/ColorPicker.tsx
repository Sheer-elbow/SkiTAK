import { TEAM_COLORS, type TeamColor } from '@/types'
import clsx from 'clsx'

export function ColorPicker({ value, onChange }: {
  value: TeamColor
  onChange: (color: TeamColor) => void
}) {
  return (
    <div className="flex gap-1 flex-wrap flex-1">
      {(Object.keys(TEAM_COLORS) as TeamColor[]).map((c) => (
        <button
          key={c}
          type="button"
          onClick={() => onChange(c)}
          aria-pressed={value === c}
          aria-label={c}
          className={clsx(
            'w-6 h-6 rounded-full border-2 transition-transform hover:scale-110',
            value === c ? 'border-white scale-110' : 'border-transparent',
          )}
          style={{ background: TEAM_COLORS[c] }}
          title={c}
        />
      ))}
    </div>
  )
}
