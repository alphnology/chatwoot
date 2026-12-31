<script setup>
import { computed, ref, toRef, watch } from 'vue';
import { useStore } from 'vuex';
import { useI18n } from 'vue-i18n';
import { useAlert } from 'dashboard/composables';
import InboxesAPI from 'dashboard/api/inboxes';
import NextInput from 'dashboard/components-next/input/Input.vue';
import NextButton from 'dashboard/components-next/button/Button.vue';
import { INBOX_TYPES } from 'dashboard/helper/inbox';
import TelegramLogin from '../components/TelegramLogin.vue';
import CallSettingsSection from './calls/CallSettingsSection.vue';
import CallSettingsOption from './calls/CallSettingsOption.vue';
import CallWhoRings from './calls/CallWhoRings.vue';
import CallAfterCall from './calls/CallAfterCall.vue';
import CallBusinessHours from './calls/CallBusinessHours.vue';
import {
  useCallSettingsForm,
  sharedSavedValues,
  sharedSteps,
} from './calls/useCallSettingsForm';

// Connects the inbox to a Telegram account at the voice gateway, whose calls then ring its agents
const props = defineProps({
  inbox: {
    type: Object,
    required: true,
  },
});

const emit = defineEmits(['openBusinessHours']);

const store = useStore();
const { t } = useI18n();
const label = key => t(`INBOX_MGMT.CALL_SETTINGS.${key}`);

const { form, isSaving, isDirty, save } = useCallSettingsForm(
  toRef(props, 'inbox'),
  () => sharedSavedValues(props.inbox),
  (changed, values) => sharedSteps(props.inbox.id, changed, values)
);

const isConnected = computed(() => !!props.inbox.voice_enabled);
const isLoggedOut = computed(() => !!props.inbox.reauthorization_required);
// This inbox is its Telegram account: deleting the inbox is what logs it out
const isOwnChannel = computed(
  () => props.inbox.channel_type === INBOX_TYPES.TELEGRAM_ACCOUNT
);
const isReplacing = ref(false);
const isConnecting = ref(false);
const phoneNumber = ref('');
const reload = () =>
  store.dispatch('inboxes/getItem', props.inbox.id).catch(() => {});

watch(
  () => props.inbox.id,
  () => {
    phoneNumber.value = '';
    isReplacing.value = false;
  }
);

const changeConnection = async request => {
  isConnecting.value = true;
  try {
    await request();
    phoneNumber.value = '';
    isReplacing.value = false;
    await reload();
  } catch (error) {
    const { data } = error?.response || {};
    useAlert(
      data?.message || data?.error || t('INBOX_MGMT.EDIT.API.ERROR_MESSAGE')
    );
  } finally {
    isConnecting.value = false;
  }
};

const connect = () =>
  changeConnection(() =>
    InboxesAPI.connectTelegramCalling(props.inbox.id, phoneNumber.value)
  );
const disconnect = () =>
  changeConnection(() => InboxesAPI.disconnectTelegramCalling(props.inbox.id));

const onLoggedIn = async () => {
  await reload();
  useAlert(t('INBOX_MGMT.ADD.TELEGRAM_LOGIN.CONNECTED'));
};
</script>

<template>
  <div
    class="flex flex-col divide-y outline outline-1 -outline-offset-1 outline-n-weak rounded-xl divide-n-weak"
  >
    <CallSettingsSection
      :title="label('TELEGRAM.TITLE')"
      :description="label('TELEGRAM.DESCRIPTION')"
    >
      <TelegramLogin
        v-if="isConnected && isLoggedOut && !isReplacing"
        :inbox-id="inbox.id"
        :phone-number="inbox.telegram_calling_account"
        @connected="onLoggedIn"
        @change-number="isReplacing = true"
      />
      <div
        v-else-if="isConnected"
        class="flex flex-wrap items-center gap-2 text-body-main"
      >
        <span
          v-if="!isLoggedOut"
          class="px-2 py-0.5 rounded-md bg-n-teal-3 text-n-teal-11 text-sm"
        >
          {{ label('CALLING.CONNECTED') }}
        </span>
        <span class="text-n-slate-12">
          {{ inbox.telegram_calling_account }}
        </span>
        <NextButton
          :label="label('TELEGRAM.CHANGE')"
          link
          sm
          @click="isReplacing = !isReplacing"
        />
        <NextButton
          v-if="!isOwnChannel"
          v-tooltip.top="label('TELEGRAM.DISCONNECT_HELP')"
          :label="label('TELEGRAM.DISCONNECT')"
          :is-loading="isConnecting && !isReplacing"
          link
          ruby
          sm
          @click="disconnect"
        />
      </div>
      <form
        v-if="!isConnected || isReplacing"
        class="flex flex-col gap-4"
        @submit.prevent="connect"
      >
        <NextInput
          v-model="phoneNumber"
          type="tel"
          autocomplete="off"
          :label="t('INBOX_MGMT.ADD.TELEGRAM_CALLS.PHONE_LABEL')"
          :placeholder="t('INBOX_MGMT.ADD.TELEGRAM_CALLS.PHONE_PLACEHOLDER')"
          :message="t('INBOX_MGMT.ADD.TELEGRAM_CALLS.PHONE_HELP')"
        />
        <div class="flex justify-end">
          <NextButton
            type="submit"
            :label="label('TELEGRAM.CONNECT')"
            :disabled="!phoneNumber.trim()"
            :is-loading="isConnecting"
            sm
          />
        </div>
      </form>
    </CallSettingsSection>

    <template v-if="isConnected">
      <div
        class="flex flex-col divide-y divide-n-weak"
        :class="{ 'pointer-events-none opacity-60': isSaving }"
      >
        <CallSettingsSection
          :title="label('INCOMING.TITLE')"
          :description="label('INCOMING.WHATSAPP_DESCRIPTION')"
        >
          <CallSettingsOption
            v-model="form.inboundCallsEnabled"
            :label="label('CALLING.WHATSAPP_ACCEPT_INCOMING')"
            :help="label('TELEGRAM.TAKE_INCOMING_HELP')"
          />
          <CallWhoRings
            v-model:ring-strategy="form.ringStrategy"
            v-model:ring-step-seconds="form.ringStepSeconds"
            v-model:assignee-rings-first="form.assigneeRingsFirst"
            :inbox-id="inbox.id"
            :saved-step-seconds="inbox.ring_step_seconds"
          />
        </CallSettingsSection>

        <CallSettingsSection
          :title="label('OUT_OF_HOURS.TITLE')"
          :description="label('OUT_OF_HOURS.DESCRIPTION')"
        >
          <CallBusinessHours
            v-model="form.businessHoursCallsEnabled"
            :inbox="inbox"
            :help="label('TELEGRAM.HOURS_HELP')"
            @open-business-hours="emit('openBusinessHours')"
          />
        </CallSettingsSection>

        <CallSettingsSection
          :title="label('AFTER_CALL.TITLE')"
          :description="label('AFTER_CALL.DESCRIPTION')"
        >
          <CallAfterCall
            v-model:call-cooldown-seconds="form.callCooldownSeconds"
            v-model:recording-enabled="form.recordingEnabled"
            :saved-cooldown-seconds="inbox.call_cooldown_seconds"
            :record-help="label('TELEGRAM.RECORD_HELP')"
            hide-transcription
          />
        </CallSettingsSection>
      </div>

      <div class="flex justify-end px-5 py-4">
        <NextButton
          :label="label('SAVE')"
          :is-loading="isSaving"
          :disabled="!isDirty"
          @click="save"
        />
      </div>
    </template>
  </div>
</template>
