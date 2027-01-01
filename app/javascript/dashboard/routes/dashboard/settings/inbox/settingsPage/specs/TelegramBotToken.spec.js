import { flushPromises, mount } from '@vue/test-utils';
import { createStore } from 'vuex';
import { useAlert } from 'dashboard/composables';
import TelegramBotToken from '../TelegramBotToken.vue';

vi.mock('dashboard/composables', () => ({ useAlert: vi.fn() }));
vi.mock('vue-i18n', async importOriginal => ({
  ...(await importOriginal()),
  useI18n: () => ({ t: key => key }),
}));

const updateInbox = vi.fn();
const mountComponent = () =>
  mount(TelegramBotToken, {
    props: { inbox: { id: 7 } },
    global: {
      plugins: [
        createStore({
          modules: { inboxes: { namespaced: true, actions: { updateInbox } } },
        }),
      ],
      stubs: {
        SettingsFieldSection: { template: '<section><slot /></section>' },
        NextButton: {
          props: ['disabled'],
          template: '<button :disabled="disabled" />',
        },
        'woot-input': {
          props: ['modelValue'],
          emits: ['update:modelValue'],
          template:
            '<input :value="modelValue" @input="$emit(\'update:modelValue\', $event.target.value)" />',
        },
      },
    },
  });

describe('TelegramBotToken', () => {
  beforeEach(() => vi.clearAllMocks());

  it('saves the new token and clears the field', async () => {
    updateInbox.mockResolvedValue();
    const wrapper = mountComponent();
    expect(wrapper.find('button').element.disabled).toBe(true);

    await wrapper.find('input').setValue(' 123:new ');
    await wrapper.find('form').trigger('submit');
    await flushPromises();

    expect(updateInbox.mock.calls[0][1]).toEqual({
      id: 7,
      formData: false,
      channel: { bot_token: '123:new' },
    });
    expect(wrapper.find('input').element.value).toBe('');
    expect(useAlert).toHaveBeenCalledWith(
      'INBOX_MGMT.ADD.TELEGRAM_CHANNEL.REPLACE_TOKEN.SUCCESS'
    );
  });

  it('shows why a token was refused and keeps it in the field', async () => {
    updateInbox.mockRejectedValue(new Error('Another bot'));
    const wrapper = mountComponent();

    await wrapper.find('input').setValue('999:other');
    await wrapper.find('form').trigger('submit');
    await flushPromises();

    expect(useAlert).toHaveBeenCalledWith('Another bot');
    expect(wrapper.find('input').element.value).toBe('999:other');
  });
});
