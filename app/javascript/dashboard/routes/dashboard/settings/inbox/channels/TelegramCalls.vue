<script setup>
import { computed, ref } from 'vue';
import { useStore } from 'vuex';
import { useI18n } from 'vue-i18n';
import { useRouter } from 'vue-router';
import InboxesAPI from 'dashboard/api/inboxes';
import NextInput from 'dashboard/components-next/input/Input.vue';
import NextButton from 'dashboard/components-next/button/Button.vue';
import PageHeader from '../../SettingsSubPageHeader.vue';
import TelegramLogin from '../components/TelegramLogin.vue';

// The inbox is created with the first step, so a login that is left halfway can be finished in its settings
const store = useStore();
const router = useRouter();
const { t } = useI18n();
const label = key => t(`INBOX_MGMT.ADD.TELEGRAM_CALLS.${key}`);

const name = ref('');
const phoneNumber = ref('');
const inbox = ref(null);
const isLoggingIn = ref(false);
const isSaving = ref(false);
const error = ref('');
const canContinue = computed(
  () => !!name.value.trim() && !!phoneNumber.value.trim()
);

const saveNumber = async () => {
  if (!inbox.value) {
    return store.dispatch('inboxes/createTelegramAccountChannel', {
      name: name.value.trim(),
      phone_number: phoneNumber.value,
    });
  }
  const { data } = await InboxesAPI.connectTelegramCalling(
    inbox.value.id,
    phoneNumber.value
  );
  return data;
};

const start = async () => {
  isSaving.value = true;
  error.value = '';
  try {
    inbox.value = await saveNumber();
    isLoggingIn.value = true;
  } catch (e) {
    const { message, error: reason } = e?.response?.data || {};
    error.value = message || reason || label('ERROR');
  } finally {
    isSaving.value = false;
  }
};

const finish = () =>
  router.replace({
    name: 'settings_inboxes_add_agents',
    params: { page: 'new', inbox_id: inbox.value.id },
  });
</script>

<template>
  <div class="h-full w-full p-6 col-span-6">
    <PageHeader
      :header-title="
        isLoggingIn ? t('INBOX_MGMT.ADD.TELEGRAM_LOGIN.TITLE') : label('TITLE')
      "
      :header-content="isLoggingIn ? '' : label('DESC')"
    />
    <TelegramLogin
      v-if="isLoggingIn"
      class="max-w-md"
      :inbox-id="inbox.id"
      :phone-number="inbox.telegram_calling_account"
      @connected="finish"
      @change-number="isLoggingIn = false"
    />
    <form v-else class="flex flex-col max-w-md gap-4" @submit.prevent="start">
      <NextInput
        v-if="!inbox"
        v-model="name"
        :label="label('NAME_LABEL')"
        :placeholder="label('NAME_PLACEHOLDER')"
      />
      <NextInput
        v-model="phoneNumber"
        type="tel"
        autocomplete="off"
        :label="label('PHONE_LABEL')"
        :placeholder="label('PHONE_PLACEHOLDER')"
        :message="error || label('PHONE_HELP')"
        :message-type="error ? 'error' : 'info'"
      />
      <div>
        <NextButton
          type="submit"
          :label="label('CONTINUE')"
          :disabled="!canContinue"
          :is-loading="isSaving"
        />
      </div>
    </form>
  </div>
</template>
