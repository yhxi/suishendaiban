// Shared semantic surface roles for the native ArkUI screens.
export class NativeTone {
  static readonly surface: string = '#FFFFFF';
  static readonly background: string = '#EFF4F0';
  static readonly ink: string = '#172E27';
  static readonly secondary: string = '#52675C';
  static readonly accent: string = '#21614E';
  static readonly selected: string = '#D5E8DD';
  static readonly quiet: string = '#E6EFE8';
  static readonly border: string = '#DCE7DF';
  static readonly subduedSurface: string = '#F6F9F6';
  static readonly summaryStart: string = '#E3F0E5';
  static readonly summaryEnd: string = '#CAE3D6';
  static readonly summarySecondary: string = '#365447';
  static readonly summaryTrack: string = '#AFCDBD';
  static readonly summaryDivider: string = '#ADCABA';
}

export function nativeIcon(name: string): string {
  switch (name) {
    case 'list': return 'M 8 5 H 21 M 8 12 H 21 M 8 19 H 21 M 2.5 5 L 3.5 6 L 5.5 3.5 M 2.5 12 L 3.5 13 L 5.5 10.5 M 2.5 19 L 3.5 20 L 5.5 17.5';
    case 'calendar': return 'M 5 5 H 19 Q 21 5 21 7 V 19 Q 21 21 19 21 H 5 Q 3 21 3 19 V 7 Q 3 5 5 5 Z M 3 10 H 21 M 7 3 V 7 M 17 3 V 7 M 7 14 H 9 M 13 14 H 15 M 7 17 H 9';
    case 'browse': return 'M 5 4 H 19 Q 21 4 21 6 V 10 Q 21 12 19 12 H 5 Q 3 12 3 10 V 6 Q 3 4 5 4 Z M 5 16 H 19 Q 21 16 21 18 V 19 Q 21 21 19 21 H 5 Q 3 21 3 19 V 18 Q 3 16 5 16 Z M 7 8 H 15';
    case 'menu': return 'M 4 6 H 20 M 4 12 H 17 M 4 18 H 20';
    case 'settings': return 'M 10 3 H 14 L 14.6 5.5 L 16.3 6.5 L 18.8 5.8 L 21 9.2 L 19.3 11 V 13 L 21 14.8 L 18.8 18.2 L 16.3 17.5 L 14.6 18.5 L 14 21 H 10 L 9.4 18.5 L 7.7 17.5 L 5.2 18.2 L 3 14.8 L 4.7 13 V 11 L 3 9.2 L 5.2 5.8 L 7.7 6.5 L 9.4 5.5 Z M 15 12 A 3 3 0 1 1 9 12 A 3 3 0 1 1 15 12';
    case 'back': return 'M 15 5 L 8 12 L 15 19';
    case 'next': return 'M 9 5 L 16 12 L 9 19';
    case 'search': return 'M 16.5 10 A 6.5 6.5 0 1 1 3.5 10 A 6.5 6.5 0 1 1 16.5 10 M 15 15 L 20 20';
    case 'close': return 'M 6 6 L 18 18 M 18 6 L 6 18';
    default: return 'M 5 12 H 19 M 12 5 V 19';
  }
}

// Density-aware native images; avoid Path coordinates interpreted as pixels on phone.
export function nativeIconResource(name: string, tint: string): Resource {
  switch (name) {
    case 'list': return tint === NativeTone.accent ? $r('app.media.nav_list_accent') : $r('app.media.nav_list_secondary');
    case 'calendar': return tint === NativeTone.accent ? $r('app.media.nav_calendar_accent') : $r('app.media.nav_calendar_secondary');
    case 'browse': return tint === NativeTone.accent ? $r('app.media.nav_browse_accent') : $r('app.media.nav_browse_secondary');
    case 'menu': return $r('app.media.nav_menu_ink');
    case 'settings': return $r('app.media.nav_settings_ink');
    case 'back': return $r('app.media.nav_back_ink');
    case 'next': return tint === NativeTone.accent ? $r('app.media.nav_next_accent') : $r('app.media.nav_next_secondary');
    case 'search': return $r('app.media.nav_search_secondary');
    case 'close': return $r('app.media.nav_close_ink');
    default: return $r('app.media.nav_next_secondary');
  }
}
