import { expect, test } from 'bun:test';
import { clip } from './text';

test('should return the text unchanged when it is within the limit', () => {
  expect(clip('hello', 200)).toBe('hello');
});

test('should keep a whole emoji when the emoji sits at character 200', () => {
  const s = 'a'.repeat(199) + '😀' + 'tail';
  const out = clip(s, 200);
  expect([...out].length).toBe(200);
  expect(out.endsWith('😀')).toBe(true);
  expect(out.isWellFormed()).toBe(true);
});

test('should drop the emoji whole when it would be character 201', () => {
  const out = clip('a'.repeat(200) + '😀', 200);
  expect(out).toBe('a'.repeat(200));
});

test('should count characters, not UTF-16 units, when the text is all emoji', () => {
  const out = clip('😀'.repeat(300), 200);
  expect([...out].length).toBe(200);
  expect(out.isWellFormed()).toBe(true);
});

test('should count a lone high surrogate as one character when an ordinary character follows it', () => {
  const out = clip('\ud83dab', 2);
  expect(out).toBe('\ud83da');
});
