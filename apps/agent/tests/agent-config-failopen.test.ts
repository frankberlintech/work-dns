import { describe, it, expect } from 'vitest';
import { loadAgentConfig } from '../src/config.js';

const base = { AGENT_GATEWAY_URL: 'https://gw.example.com/dns-query', AGENT_DEVICE_TOKEN_FILE: '/tmp/token' };

describe('AGENT_FAIL_OPEN_MAX_MINUTES', () => {
    it('defaults to 15 minutes, and a blank value counts as unset', () => {
        expect(loadAgentConfig(base).failOpenMaxMinutes).toBe(15);
        expect(loadAgentConfig({ ...base, AGENT_FAIL_OPEN_MAX_MINUTES: '  ' }).failOpenMaxMinutes).toBe(15);
    });

    it('accepts whole and decimal values inside the bounds', () => {
        for (const [value, expected] of [['1', 1], ['2.5', 2.5], ['15', 15], ['60', 60]] as const) {
            expect(loadAgentConfig({ ...base, AGENT_FAIL_OPEN_MAX_MINUTES: value }).failOpenMaxMinutes).toBe(expected);
        }
    });

    it('refuses values outside the bounds and anything that is not a plain number', () => {
        for (const value of ['0', '0.5', '61', '1000', '-5', 'abc', '1e1', '0x10', '15 minutes', '1.234', 'Infinity', 'NaN']) {
            expect(() => loadAgentConfig({ ...base, AGENT_FAIL_OPEN_MAX_MINUTES: value }), value).toThrow(
                /AGENT_FAIL_OPEN_MAX_MINUTES must be a number from 1 to 60/
            );
        }
    });

    it('reports it together with other problems', () => {
        expect(() => loadAgentConfig({ ...base, AGENT_FAIL_OPEN_MAX_MINUTES: '0', AGENT_FALLBACK_DOH: 'https://cloudflare-dns.com/dns-query' })).toThrow(
            /AGENT_FALLBACK_DOH must use an IP address[\s\S]*AGENT_FAIL_OPEN_MAX_MINUTES must be a number/
        );
    });
});
