import ApiClient from '../ApiClient';

class TelegramAccountChannel extends ApiClient {
  constructor() {
    super('channels/telegram_account_channel', { accountScoped: true });
  }
}

export default new TelegramAccountChannel();
