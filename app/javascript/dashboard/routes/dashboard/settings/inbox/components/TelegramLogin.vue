<script setup>
import { computed, onMounted, onUnmounted, ref } from 'vue';
import { useI18n } from 'vue-i18n';
import InboxesAPI from 'dashboard/api/inboxes';
import NextInput from 'dashboard/components-next/input/Input.vue';
import NextButton from 'dashboard/components-next/button/Button.vue';
import Spinner from 'dashboard/components-next/spinner/Spinner.vue';

// Logs the inbox's account in to Telegram: the code Telegram sends, then the two-step password if there is one
const props = defineProps({
  inboxId: { type: Number, required: true },
  phoneNumber: { type: String, default: '' },
});

const emit = defineEmits(['connected', 'changeNumber']);

const POLL_INTERVAL = 2000;
// A code usually arrives within seconds
const SLOW_AFTER = 30000;
const SENDING = ['REQUESTED', 'DISPATCHED'];
const ERRORS = [
  'INVALID_CODE',
  'INVALID_PASSWORD',
  'CODE_EXPIRED',
  'RATE_LIMITED',
  'IDENTITY_MISMATCH',
];

const { t } = useI18n();
const label = (key, params) =>
  t(`INBOX_MGMT.ADD.TELEGRAM_LOGIN.${key}`, params);

const status = ref('');
const errorCode = ref('');
// What the server answered to a refused request
const requestError = ref('');
const isChecking = ref(false);
const isSending = ref(false);
const secret = ref('');
// Seconds until another code can be asked for
const codeWait = ref(0);
const waitingSince = ref(null);
const isSlow = ref(false);
let timer = null;
let isActive = true;

const needsPassword = computed(() => status.value === 'AWAITING_PASSWORD');
const needsCode = computed(() => status.value === 'AWAITING_CODE');
const isWaiting = computed(
  () => !status.value || SENDING.includes(status.value) || isChecking.value
);
const errorMessage = computed(() => {
  if (requestError.value) return requestError.value;
  if (isWaiting.value) return '';
  if (ERRORS.includes(errorCode.value))
    return label(`ERRORS.${errorCode.value}`);
  return ['FAILED', 'INTERRUPTED'].includes(status.value)
    ? label('ERRORS.GENERIC')
    : '';
});

const waitTime = computed(() => {
  const seconds = String(codeWait.value % 60).padStart(2, '0');
  return `${Math.floor(codeWait.value / 60)}:${seconds}`;
});

const apply = data => {
  if (data.status !== status.value) secret.value = '';
  status.value = data.status;
  errorCode.value = data.error_code || '';
  isChecking.value = !!data.checking;
  codeWait.value = data.code_wait || 0;
  if (!isWaiting.value) waitingSince.value = null;
  else waitingSince.value ??= Date.now();
  isSlow.value =
    !!waitingSince.value && Date.now() - waitingSince.value > SLOW_AFTER;
  if (data.status === 'CONNECTED') {
    clearTimeout(timer);
    emit('connected');
  }
};

const readError = error => {
  const { message, error: reason } = error?.response?.data || {};
  return message || reason || label('ERRORS.GENERIC');
};

const poll = async () => {
  clearTimeout(timer);
  try {
    const { data } = await InboxesAPI.getTelegramLogin(props.inboxId);
    // An answer to an older question must not undo what was just sent
    if (!isSending.value && isActive) apply(data);
  } catch (error) {
    // Nothing to show yet: say why. Later, the next try decides.
    if (!status.value) requestError.value = readError(error);
  }
  clearTimeout(timer);
  if (isActive && status.value !== 'CONNECTED')
    timer = setTimeout(poll, POLL_INTERVAL);
};

const send = async request => {
  isSending.value = true;
  requestError.value = '';
  try {
    const { data } = await request();
    secret.value = '';
    apply(data);
  } catch (error) {
    requestError.value = readError(error);
  } finally {
    isSending.value = false;
  }
};

const requestCode = () =>
  send(() => InboxesAPI.requestTelegramCode(props.inboxId));

const submit = () => {
  const value = secret.value;
  return send(() =>
    InboxesAPI.submitTelegramLogin(
      props.inboxId,
      needsPassword.value
        ? { password: value }
        : { login_code: value.replace(/\D/g, '') }
    )
  );
};

onMounted(poll);
onUnmounted(() => {
  isActive = false;
  clearTimeout(timer);
});
</script>

<template>
  <div class="flex flex-col gap-4">
    <div v-if="phoneNumber" class="text-body-main text-n-slate-12">
      {{ label('ACCOUNT', { phone: phoneNumber }) }}
    </div>

    <p
      v-if="isWaiting && !requestError"
      class="flex items-center gap-2 mb-0 text-body-main text-n-slate-11"
      role="status"
    >
      <Spinner />
      {{ isChecking ? label('CHECKING') : label('SENDING') }}
    </p>
    <p v-if="isSlow" class="mb-0 text-body-main text-n-slate-11">
      {{ label('SLOW') }}
    </p>

    <form
      v-if="(needsCode || needsPassword) && !isChecking"
      class="flex flex-col gap-4"
      @submit.prevent="submit"
    >
      <NextInput
        :key="status"
        v-model="secret"
        :type="needsPassword ? 'password' : 'text'"
        :inputmode="needsPassword ? undefined : 'numeric'"
        :autocomplete="needsPassword ? 'off' : 'one-time-code'"
        autofocus
        :label="needsPassword ? label('PASSWORD_LABEL') : label('CODE_LABEL')"
        :message="
          errorMessage ||
          (needsPassword ? label('PASSWORD_HELP') : label('CODE_HELP'))
        "
        :message-type="errorMessage ? 'error' : 'info'"
      />
      <div>
        <NextButton
          type="submit"
          :label="label('SUBMIT')"
          :disabled="!secret.trim()"
          :is-loading="isSending"
          sm
        />
      </div>
    </form>

    <div v-else-if="!isWaiting" class="flex flex-col items-start gap-3">
      <p class="mb-0 text-body-main text-n-slate-11">
        {{ label('LOGGED_OUT') }}
      </p>
      <NextButton
        :label="label('SEND_CODE')"
        :is-loading="isSending"
        :disabled="codeWait > 0"
        sm
        @click="requestCode"
      />
      <p v-if="codeWait" class="mb-0 text-body-main text-n-slate-11">
        {{ label('CODE_WAIT', { time: waitTime }) }}
      </p>
    </div>

    <p
      v-if="errorMessage && !((needsCode || needsPassword) && !isChecking)"
      class="mb-0 text-body-main text-n-ruby-11"
      role="alert"
    >
      {{ errorMessage }}
    </p>

    <div>
      <NextButton
        :label="label('OTHER_NUMBER')"
        link
        sm
        @click="emit('changeNumber')"
      />
    </div>
  </div>
</template>
