import { flushPromises, mount } from '@vue/test-utils';
import InboxesAPI from 'dashboard/api/inboxes';
import TelegramLogin from '../TelegramLogin.vue';

vi.mock('vue-i18n', () => ({
  useI18n: () => ({
    t: (key, { time = '' } = {}) => key.split('TELEGRAM_LOGIN.').pop() + time,
  }),
}));
vi.mock('dashboard/api/inboxes', () => ({
  default: {
    getTelegramLogin: vi.fn(),
    requestTelegramCode: vi.fn(),
    submitTelegramLogin: vi.fn(),
  },
}));

const answers = (method, ...states) =>
  states.forEach(data =>
    InboxesAPI[method].mockResolvedValueOnce({ data: { ...data } })
  );
const nextPoll = async () => {
  vi.advanceTimersByTime(2000);
  await flushPromises();
};
const open = async () => {
  const wrapper = mount(TelegramLogin, { props: { inboxId: 7 } });
  await flushPromises();
  return wrapper;
};
const enter = async (wrapper, value) => {
  await wrapper.find('input').setValue(value);
  await wrapper.find('form').trigger('submit');
  await flushPromises();
};

describe('TelegramLogin', () => {
  beforeEach(() => vi.useFakeTimers());
  afterEach(() => {
    vi.useRealTimers();
    vi.resetAllMocks();
  });

  it('asks for the code, then the password, and tells when it is connected', async () => {
    answers('getTelegramLogin', { status: 'REQUESTED' });
    const wrapper = await open();
    expect(wrapper.text()).toContain('SENDING');
    expect(wrapper.find('input').exists()).toBe(false);

    answers('getTelegramLogin', { status: 'AWAITING_CODE' });
    await nextPoll();
    answers('submitTelegramLogin', { status: 'AWAITING_CODE', checking: true });
    await enter(wrapper, '98 765');
    expect(InboxesAPI.submitTelegramLogin).toHaveBeenCalledWith(7, {
      login_code: '98765',
    });
    expect(wrapper.text()).toContain('CHECKING');

    answers('getTelegramLogin', { status: 'AWAITING_PASSWORD' });
    await nextPoll();
    expect(wrapper.find('input').attributes('type')).toBe('password');
    expect(wrapper.find('input').element.value).toBe('');
    answers('submitTelegramLogin', { status: 'CONNECTED' });
    await enter(wrapper, ' secret ');
    expect(InboxesAPI.submitTelegramLogin).toHaveBeenLastCalledWith(7, {
      password: ' secret ',
    });
    expect(wrapper.emitted('connected')).toHaveLength(1);

    const polls = InboxesAPI.getTelegramLogin.mock.calls.length;
    await nextPoll();
    expect(InboxesAPI.getTelegramLogin).toHaveBeenCalledTimes(polls);
  });

  it('keeps what is being typed while it waits, and says when a code was wrong', async () => {
    answers(
      'getTelegramLogin',
      { status: 'AWAITING_CODE' },
      { status: 'AWAITING_CODE', error_code: 'INVALID_CODE' }
    );
    const wrapper = await open();
    await wrapper.find('input').setValue('123');
    await nextPoll();

    expect(wrapper.find('input').element.value).toBe('123');
    expect(wrapper.text()).toContain('ERRORS.INVALID_CODE');
  });

  it('counts down to when a new code can be asked for', async () => {
    answers(
      'getTelegramLogin',
      { status: 'FAILED', code_wait: 62 },
      { status: 'FAILED', code_wait: 0 }
    );
    const wrapper = await open();
    expect(wrapper.text()).toContain('ERRORS.GENERIC');
    expect(wrapper.text()).toContain('CODE_WAIT1:02');
    expect(wrapper.find('button').attributes('disabled')).toBeDefined();

    await nextPoll();
    expect(wrapper.text()).not.toContain('CODE_WAIT');
    expect(wrapper.find('button').attributes('disabled')).toBeUndefined();
  });

  it('offers a new code after a login that ended, and shows why one is refused', async () => {
    answers('getTelegramLogin', { status: 'INTERRUPTED' });
    const wrapper = await open();
    expect(wrapper.text()).toContain('ERRORS.GENERIC');

    InboxesAPI.requestTelegramCode.mockRejectedValueOnce({
      response: { data: { message: 'Wait 5 minutes' } },
    });
    await wrapper.find('button').trigger('click');
    await flushPromises();
    expect(wrapper.text()).toContain('Wait 5 minutes');
  });
});
