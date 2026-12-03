import { describe, it, expect } from 'vitest';
import type { APIContext } from 'astro';
import { editUrlFor, onRequest, tocSize } from './route-data';

describe('editUrlFor', () => {
  it('points at the docs page\'s Markdown file on GitHub', () => {
    expect(editUrlFor('install').href).toBe('https://github.com/rizanw/golem/edit/main/docs/install.md');
    expect(editUrlFor('web-console-security').href).toBe(
      'https://github.com/rizanw/golem/edit/main/docs/web-console-security.md',
    );
  });
});

describe('route middleware', () => {
  const call = async (id: string, editUrl?: false | string, toc?: { items: unknown[] }) => {
    const route = { entry: { id, data: { editUrl } }, editUrl: undefined as URL | undefined, toc };
    await onRequest({ locals: { starlightRoute: route } } as unknown as APIContext, async () => {});
    return route;
  };
  const run = async (id: string, editUrl?: false | string) => (await call(id, editUrl)).editUrl;
  const item = (...children: object[]) => ({ children });

  it('drops a table of contents that holds only Overview', async () => {
    expect((await call('remote-access', undefined, { items: [item()] })).toc).toBeUndefined();
    expect((await call('remote-access', undefined, { items: [] })).toc).toBeUndefined();
  });

  it('keeps a table of contents with headings', async () => {
    const toc = { items: [item(), item()] };
    expect((await call('install', undefined, toc)).toc).toBe(toc);
    const nested = { items: [item(item())] };
    expect((await call('install', undefined, nested)).toc).toBe(nested);
  });

  it('counts nested entries', () => {
    expect(tocSize([item(item(), item(item()))] as never)).toBe(4);
  });

  it('sets the edit link from the entry id', async () => {
    expect((await run('first-run'))?.href).toBe('https://github.com/rizanw/golem/edit/main/docs/first-run.md');
  });

  it('leaves pages that opt out without a link', async () => {
    expect(await run('404', false)).toBeUndefined();
  });
});
