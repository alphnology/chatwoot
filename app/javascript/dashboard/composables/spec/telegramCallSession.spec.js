import TelegramCallsAPI from 'dashboard/api/channel/telegram/telegramCallsAPI';
import WhatsappCallsAPI from 'dashboard/api/channel/whatsapp/whatsappCallsAPI';
import {
  hasActiveWhatsappCall,
  isLocalWhatsappCall,
  sendWhatsappTerminateBeacon,
  useWhatsappCallSession,
} from '../useWhatsappCallSession';

vi.mock('dashboard/api/channel/telegram/telegramCallsAPI', () => ({
  default: {
    accept: vi.fn(),
    initiate: vi.fn(),
    reject: vi.fn(),
    terminate: vi.fn(),
  },
}));
vi.mock('dashboard/api/channel/whatsapp/whatsappCallsAPI', () => ({
  default: { accept: vi.fn(), reject: vi.fn(), terminate: vi.fn() },
}));
vi.mock('js-cookie', () => ({
  default: { get: () => JSON.stringify({ uid: 'agent' }) },
}));

const track = { kind: 'audio', stop: vi.fn() };
let connection;

class FakePeerConnection {
  constructor(config) {
    this.config = config;
    this.iceGatheringState = 'complete';
    this.setRemoteDescription = vi.fn();
    this.addTrack = vi.fn();
    this.close = vi.fn();
    connection = this;
  }

  createOffer() {
    return Promise.resolve({ type: 'offer', sdp: `offer ${!!this.config}` });
  }

  setLocalDescription(description) {
    this.localDescription = description;
  }
}

describe('Telegram calls in the browser call session', () => {
  const session = useWhatsappCallSession();
  const accept = () =>
    session.acceptIncomingCall({ callId: 7, provider: 'telegram' });

  beforeEach(() => {
    vi.clearAllMocks();
    vi.stubGlobal('RTCPeerConnection', FakePeerConnection);
    vi.stubGlobal(
      'MediaStream',
      vi.fn(function MediaStream() {
        this.getTracks = () => [];
      })
    );
    vi.stubGlobal('navigator', {
      mediaDevices: {
        getUserMedia: async () => ({ getTracks: () => [track] }),
      },
    });
    TelegramCallsAPI.accept.mockResolvedValue({ sdp_answer: 'answer' });
    TelegramCallsAPI.terminate.mockResolvedValue({});
  });

  afterEach(async () => {
    await session.endActiveCall();
    vi.unstubAllGlobals();
  });

  it('offers first, then applies the answer of the gateway', async () => {
    await accept();

    expect(TelegramCallsAPI.accept).toHaveBeenCalledWith(7, 'offer true');
    expect(connection.config).toEqual({});
    expect(connection.setRemoteDescription).toHaveBeenCalledWith({
      type: 'answer',
      sdp: 'answer',
    });
    expect(isLocalWhatsappCall(7)).toBe(true);
    expect(WhatsappCallsAPI.accept).not.toHaveBeenCalled();
  });

  it('releases the microphone when the call cannot be accepted', async () => {
    TelegramCallsAPI.accept.mockRejectedValue(new Error('taken'));

    await expect(accept()).rejects.toThrow('taken');
    expect(track.stop).toHaveBeenCalled();
    expect(hasActiveWhatsappCall()).toBe(false);
  });

  it('hangs up and declines through the Telegram endpoints', async () => {
    await accept();
    await session.endActiveCall();
    await session.rejectIncomingCall(8, 'telegram');

    expect(TelegramCallsAPI.terminate).toHaveBeenCalledWith(7);
    expect(TelegramCallsAPI.reject).toHaveBeenCalledWith(8);
    expect(WhatsappCallsAPI.terminate).not.toHaveBeenCalled();
    expect(WhatsappCallsAPI.reject).not.toHaveBeenCalled();
  });

  it('calls a contact and applies the answer of the gateway', async () => {
    const target = { conversationId: 5 };
    const placed = { id: 9, call_id: 'uuid', sdp_answer: 'answer' };
    TelegramCallsAPI.initiate.mockResolvedValue(placed);

    expect(await session.initiateOutboundCall(target, 'telegram')).toBe(placed);
    expect(TelegramCallsAPI.initiate).toHaveBeenCalledWith(
      target,
      'offer true'
    );
    expect(connection.config).toEqual({});
    expect(connection.setRemoteDescription).toHaveBeenCalledWith({
      type: 'answer',
      sdp: 'answer',
    });
    await session.endActiveCall();
    expect(TelegramCallsAPI.terminate).toHaveBeenCalledWith(9);
  });

  it('releases the microphone when a contact cannot be called', async () => {
    TelegramCallsAPI.initiate.mockRejectedValue(new Error('not allowed'));

    await expect(
      session.initiateOutboundCall({ conversationId: 5 }, 'telegram')
    ).rejects.toThrow('not allowed');
    expect(track.stop).toHaveBeenCalled();
    expect(hasActiveWhatsappCall()).toBe(false);
    expect(session.isInitiating.value).toBe(false);
  });

  it('hangs up when the page closes', async () => {
    const fetch = vi.fn().mockResolvedValue({});
    vi.stubGlobal('fetch', fetch);
    window.history.pushState({}, '', '/app/accounts/3/dashboard');
    await accept();
    sendWhatsappTerminateBeacon();

    expect(fetch.mock.calls[0][0]).toBe(
      '/api/v1/accounts/3/telegram_calls/7/terminate'
    );
  });
});
