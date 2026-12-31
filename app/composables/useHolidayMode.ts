import { purchasingPaused, reopensAt } from '~~/shared/holiday.mjs'
export function useHolidayMode() {
  const paused = ref(purchasingPaused())
  let timer: ReturnType<typeof setTimeout> | undefined
  function refresh() {
    clearTimeout(timer)
    paused.value = purchasingPaused()
    if (paused.value) timer = setTimeout(refresh, Math.max(100, Math.min(60000, reopensAt - Date.now())))
  }
  onMounted(() => { refresh(); window.addEventListener('focus', refresh) })
  onUnmounted(() => { clearTimeout(timer); window.removeEventListener('focus', refresh) })
  return paused
}
