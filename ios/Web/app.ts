import { DEFAULT_RULES } from '../../src/domain';
import { makeProfile } from './config';

type Status = 'disconnected' | 'connecting' | 'connected' | 'disconnecting';
type Saved = { status: Status; link: string; rules: string | null };
declare global {
  interface Window {
    webkit: { messageHandlers: { vpn: { postMessage(message: object): Promise<unknown> } } };
  }
}

const form = document.querySelector('form')!;
const link = document.querySelector<HTMLTextAreaElement>('#link')!;
const rules = document.querySelector<HTMLTextAreaElement>('#rules')!;
const toggle = document.querySelector<HTMLButtonElement>('#toggle')!;
const statusText = document.querySelector('#status')!;
const errorText = document.querySelector('#error')!;
const labels: Record<Status, string> = {
  disconnected: 'VPN отключён', connecting: 'Подключение…',
  connected: 'VPN подключён', disconnecting: 'Отключение…'
};
let status: Status = 'disconnected';
let busy = true;
let revision = 0;

function request<T>(action: string, body = {}): Promise<T> {
  return window.webkit.messageHandlers.vpn.postMessage({ action, ...body }) as Promise<T>;
}

function render() {
  statusText.textContent = labels[status];
  toggle.textContent = status === 'disconnected' ? 'Подключить' : 'Отключить';
  toggle.disabled = busy || status === 'disconnecting';
  link.disabled = rules.disabled = busy || status !== 'disconnected';
}

function showError(error: unknown) {
  errorText.textContent = error instanceof Error ? error.message : String(error);
}

form.addEventListener('submit', async event => {
  event.preventDefault();
  if (busy) return;
  revision++;
  busy = true;
  errorText.textContent = '';
  render();
  try {
    status = status === 'disconnected'
      ? await request<Status>('connect', makeProfile(link.value, rules.value))
      : await request<Status>('stop');
  } catch (error) {
    showError(error);
  } finally {
    busy = false;
    render();
  }
});

async function load() {
  rules.value = DEFAULT_RULES;
  try {
    const saved = await request<Saved>('load');
    status = saved.status;
    link.value = saved.link;
    rules.value = saved.rules ?? DEFAULT_RULES;
  } catch (error) {
    showError(error);
  }
  busy = false;
  render();
  window.setInterval(async () => {
    if (busy) return;
    const generation = revision;
    try {
      const current = await request<Status>('status');
      if (generation !== revision) return;
      if (status === 'connecting' && current === 'disconnected') {
        showError('Не удалось подключиться. Проверьте конфигурацию сервера и правила.');
      }
      status = current;
      render();
    } catch (error) {
      if (generation === revision) showError(error);
    }
  }, 1000);
}

void load();
