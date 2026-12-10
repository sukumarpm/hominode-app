// Shared reservation timing. Existing unversioned bookings keep legacy behavior.
const {RegistrationError} = require('./register_resident');
const managed = booking => booking?.facilityFinancialVersion === 1;
function trustedNow(now) {
  const value = now();
  if (!Number.isSafeInteger(value) || value < 0) throw new RegistrationError('failed-precondition', 'Invalid server time.');
  return value;
}
function expiresAt(booking) {
  const value = booking.reservationExpiresAt?.toMillis?.();
  if (!Number.isSafeInteger(value)) throw new RegistrationError('failed-precondition', 'Reservation expiry requires reconciliation.');
  return value;
}
function expired(booking, nowMs) {
  if (!managed(booking)) return false;
  // The resident payment deadline does not apply once payment is reported.
  // Retain the slot for Admin verification until the actual booking starts.
  if (booking.paymentStatus === 'payment_reported') {
    return startOfBooking(booking, booking.bookingTimeZone) <= nowMs;
  }
  return booking.paymentStatus === 'awaiting_payment' && expiresAt(booking) <= nowMs;
}
function bookingStart(dayKey, slot, timeZone) {
  const match = /^(\d{1,2})(?::(\d{2}))?\s*(AM|PM)?\s*[-–—]/i.exec(slot);
  if (!match) throw new RegistrationError('failed-precondition', 'Paid facility time slots must specify a clock start time and range.');
  let hour = Number(match[1]);
  const minute = Number(match[2] || 0), period = match[3]?.toUpperCase();
  if (minute > 59 || hour > 23 || (period && (hour < 1 || hour > 12))) {
    throw new RegistrationError('failed-precondition', 'Invalid facility slot start.');
  }
  if (period) hour = hour % 12 + (period === 'PM' ? 12 : 0);
  const wall = `${dayKey}T${String(hour).padStart(2, '0')}:${String(minute).padStart(2, '0')}:00`;
  const nominal = Date.parse(`${wall}Z`);
  const formatter = new Intl.DateTimeFormat('en-GB', {timeZone, hourCycle: 'h23',
    year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit'});
  const local = value => {
    const p = Object.fromEntries(formatter.formatToParts(new Date(value)).map(item => [item.type, item.value]));
    return `${p.year}-${p.month}-${p.day}T${p.hour}:${p.minute}:${p.second}`;
  };
  const offsets = new Set();
  for (let h = -48; h <= 48; h += 6) {
    const probe = nominal + h * 3600000;
    offsets.add(Date.parse(`${local(probe)}Z`) - probe);
  }
  const matches = [...offsets].map(offset => nominal - offset).filter(value => local(value) === wall);
  if (matches.length !== 1) throw new RegistrationError('failed-precondition', 'Facility start time is ambiguous or skipped by daylight saving.');
  return matches[0];
}
function startOfBooking(booking, timeZone) {
  if (booking.bookingStartAt?.toMillis) return booking.bookingStartAt.toMillis();
  const date = booking.date?.toDate?.();
  if (!date) throw new RegistrationError('failed-precondition', 'Booking date requires reconciliation.');
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-CA', {timeZone,
    year: 'numeric', month: '2-digit', day: '2-digit'}).formatToParts(date).map(p => [p.type, p.value]));
  const key = booking.bookingDateKey || `${parts.year}-${parts.month}-${parts.day}`;
  // Historical named slots have no trustworthy clock start. Use the earliest
  // instant of their day; future-day changes remain supported, same-day ones fail closed.
  const slot = /^\d/.test(booking.timeSlot || '') ? booking.timeSlot : '00:00 - 00:01';
  return bookingStart(key, slot, timeZone);
}
function requireUpcoming(booking, timeZone, nowMs) {
  if (startOfBooking(booking, timeZone) <= nowMs) {
    throw new RegistrationError('failed-precondition', 'Only upcoming bookings before their start time can be changed.');
  }
}
module.exports = {startOfBooking, requireUpcoming, managed, expired, expiresAt, bookingStart, trustedNow};
