/// iOS UPI deep links for apps with app-specific payment URL schemes.
///
/// The prepared UPI URI is generated from the authoritative bill and community
/// payment configuration. Change only the URL scheme/path for the chosen app:
/// never alter payee, amount, currency, or transaction memo here.
enum IosUpiApp {
  googlePay('Google Pay', 'gpay', 'upi', '/pay'),
  phonePe('PhonePe', 'phonepe', 'pay', ''),
  paytm('Paytm', 'paytmmp', 'pay', '');

  const IosUpiApp(this.label, this.scheme, this.host, this.path);

  final String label;
  final String scheme;
  final String host;
  final String path;

  Uri paymentUri(Uri genericUpiUri) {
    if (genericUpiUri.scheme != 'upi' || genericUpiUri.host != 'pay') {
      throw ArgumentError.value(
        genericUpiUri,
        'genericUpiUri',
        'Expected a prepared upi://pay payment link',
      );
    }
    return genericUpiUri.replace(
      scheme: scheme,
      host: host,
      path: path,
    );
  }
}
