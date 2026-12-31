// Escape untrusted text before it goes into an HTML string. Callsigns and POI
// text come from the devices themselves (the CoT a phone sends), so a crafted
// value must not be able to inject markup into the dashboard.
const ENTITIES: Record<string, string> = {
  '&': '&amp;',
  '<': '&lt;',
  '>': '&gt;',
  '"': '&quot;',
  "'": '&#39;',
}

export function escapeHtml(value: string): string {
  return String(value ?? '').replace(/[&<>"']/g, (c) => ENTITIES[c])
}
