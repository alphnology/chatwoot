<script setup>
// [ALPHNOLOGY] replaces the token of a Telegram bot inbox, for when BotFather revoked the old one
import { computed, ref } from 'vue';
import { useI18n } from 'vue-i18n';
import { useStore } from 'vuex';
import { useAlert } from 'dashboard/composables';
import SettingsFieldSection from 'dashboard/components-next/Settings/SettingsFieldSection.vue';
import NextButton from 'dashboard/components-next/button/Button.vue';

const props = defineProps({
  inbox: {
    type: Object,
    required: true,
  },
});

const { t } = useI18n();
const store = useStore();
const botToken = ref('');
const isUpdating = ref(false);
const newToken = computed(() => botToken.value.trim());

const updateToken = async () => {
  isUpdating.value = true;
  try {
    await store.dispatch('inboxes/updateInbox', {
      id: props.inbox.id,
      formData: false,
      channel: { bot_token: newToken.value },
    });
    botToken.value = '';
    useAlert(t('INBOX_MGMT.ADD.TELEGRAM_CHANNEL.REPLACE_TOKEN.SUCCESS'));
  } catch (error) {
    useAlert(error.message || t('INBOX_MGMT.EDIT.API.ERROR_MESSAGE'));
  } finally {
    isUpdating.value = false;
  }
};
</script>

<template>
  <SettingsFieldSection
    :label="t('INBOX_MGMT.ADD.TELEGRAM_CHANNEL.REPLACE_TOKEN.TITLE')"
    :help-text="t('INBOX_MGMT.ADD.TELEGRAM_CHANNEL.REPLACE_TOKEN.HELP')"
  >
    <form class="flex items-center gap-2" @submit.prevent="updateToken">
      <woot-input
        v-model="botToken"
        type="password"
        autocomplete="off"
        class="flex-1 [&>input]:!mb-0"
        :placeholder="
          t('INBOX_MGMT.ADD.TELEGRAM_CHANNEL.REPLACE_TOKEN.PLACEHOLDER')
        "
      />
      <NextButton
        type="submit"
        :label="t('INBOX_MGMT.ADD.TELEGRAM_CHANNEL.REPLACE_TOKEN.BUTTON')"
        :disabled="!newToken || isUpdating"
        :is-loading="isUpdating"
      />
    </form>
  </SettingsFieldSection>
</template>
