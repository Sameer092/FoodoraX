import { currency, getInitials, trunc } from '@utils/utilities';

describe('currency', () => {
  it('formats numbers with two decimals', () => {
    expect(currency(12)).toBe('$12.00');
    expect(currency(3.456)).toBe('$3.46');
  });

  it('treats empty values as zero', () => {
    expect(currency(null)).toBe('$0.00');
    expect(currency(undefined)).toBe('$0.00');
  });

  it('accepts numeric strings, which is how Postgres decimals can arrive', () => {
    expect(currency('7.5')).toBe('$7.50');
  });
});

describe('getInitials', () => {
  it('uses the first letter of the first two words', () => {
    expect(getInitials('burger republic owner')).toBe('BR');
  });

  it('returns a placeholder when there is no name', () => {
    expect(getInitials('')).toBe('?');
    expect(getInitials(null)).toBe('?');
  });
});

describe('trunc', () => {
  it('leaves short text alone and shortens long text', () => {
    expect(trunc('pizza', 10)).toBe('pizza');
    expect(trunc('margherita pizza', 10)).toBe('margherita...');
    expect(trunc(null, 10)).toBe('');
  });
});
