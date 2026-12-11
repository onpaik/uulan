import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { AppearanceId } from './Models';

export interface ThemePalette {
  bg: string;
  card: string;
  inputBg: string;
  divider: string;
  border: string;
  textPrimary: string;
  textSecondary: string;
  accent: string;
  accentSoft: string;
  accentText: string;
  danger: string;
  dangerBg: string;
  dangerText: string;
  tabBg: string;
  isDark: boolean;
}

export const DARK_THEME: ThemePalette = {
  bg: '#0F1117', card: '#1B2030', inputBg: '#141824', divider: '#26FFFFFF', border: '#22FFFFFF',
  textPrimary: '#F3F5FA', textSecondary: '#9AA3B5', accent: '#3B82F6', accentSoft: '#27314A',
  accentText: '#93C5FD', danger: '#DC2626', dangerBg: '#2B161B', dangerText: '#F87171',
  tabBg: '#141824', isDark: true
};

export const LIGHT_THEME: ThemePalette = {
  bg: '#F3F5F9', card: '#FFFFFF', inputBg: '#EEF2F7', divider: '#1A000000', border: '#1A000000',
  textPrimary: '#111827', textSecondary: '#64748B', accent: '#2563EB', accentSoft: '#DBEAFE',
  accentText: '#1D4ED8', danger: '#DC2626', dangerBg: '#FEE2E2', dangerText: '#B91C1C',
  tabBg: '#FFFFFF', isDark: false
};

export function resolveTheme(appearance: AppearanceId, systemColorMode: number): ThemePalette {
  if (appearance === AppearanceId.Dark) return DARK_THEME;
  if (appearance === AppearanceId.Light) return LIGHT_THEME;
  return systemColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK ? DARK_THEME : LIGHT_THEME;
}

export function applyAppearance(context: common.UIAbilityContext, appearance: AppearanceId): void {
  let mode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
  if (appearance === AppearanceId.Light) mode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  if (appearance === AppearanceId.Dark) mode = ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  context.getApplicationContext().setColorMode(mode);
}

export function accentForeground(): string {
  return '#FFFFFF';
}
