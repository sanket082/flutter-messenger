// Only the server has access to the provider credentials.
export async function sendCode(email, code, env = process.env, send = fetch) {
  if (env.RIPPLE_DEV_CODES === '1' && env.NODE_ENV !== 'production' &&
      !env.RESEND_API_KEY && !env.WEB_ORIGIN) {
    console.log('Local Ripple confirmation code:', code);
    return;
  }
  if (!env.RESEND_API_KEY || !env.EMAIL_FROM) throw new Error('Email unavailable');
  const response = await send('https://api.resend.com/emails', {
    method: 'POST',
    headers: {
      Authorization: 'Bearer ' + env.RESEND_API_KEY,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      from: env.EMAIL_FROM,
      to: [email],
      subject: 'Confirm your Ripple account',
      text: 'Your Ripple confirmation code is ' + code +
        '. It expires in 10 minutes. Enter it only in the Ripple tab where you signed up. ' +
        'Never share it. If you did not request this, ignore this email.',
    }),
    signal: AbortSignal.timeout(7000),
  });
  if (!response.ok || !(await response.json()).id) throw new Error('Email delivery failed');
}
