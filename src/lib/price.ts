// Price preview for the booking page and the staff booking form.
// shortcut: this repeats the database's formula (private.create_booking_core) so prices show before saving;
// the database total is what is charged. Upgrade to a quote function in the database if the two ever need to differ.
export type Settings = { service_tax_rate: number; cpt_sen: number; tourism_tax_sen: number; extra_bed_sen: number; breakfast_sen: number };
export type PriceLine = { nightly_sen: number; cpt_applies: boolean; extra_bed: boolean; breakfast: number };

export function estimate(lines: PriceLine[], nights: number, s: Settings, foreign: boolean) {
  const perLine = lines.map((l) => ({
    room: l.nightly_sen * nights,
    extras: nights * ((l.extra_bed ? s.extra_bed_sen : 0) + l.breakfast * s.breakfast_sen),
  }));
  const sub = perLine.reduce((t, l) => t + l.room + l.extras, 0);
  const tax = Math.round(Number((sub * Number(s.service_tax_rate)).toFixed(6)));
  const cpt = s.cpt_sen * lines.filter((l) => l.cpt_applies).length * nights;
  const tourism = foreign ? s.tourism_tax_sen * lines.length * nights : 0;
  return { perLine, sub, tax, cpt, tourism, total: sub + tax + cpt + tourism };
}
