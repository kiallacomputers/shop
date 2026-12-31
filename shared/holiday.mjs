// Midnight on Monday 25 January 2027 in Melbourne (AEDT).
export const reopensAt = Date.parse('2027-01-25T00:00:00+11:00')
export const purchasingPaused = (now = Date.now()) => now < reopensAt
export const closureNotice = 'Kialla Computers is closed for online purchases until Monday 25 January 2027.'
