using System.Globalization;
using System.Security.Cryptography;
using System.Text;

namespace Exposure.Core;

public sealed record S3Config
{
    public string Endpoint { get; init; } = "https://s3.amazonaws.com";
    public string Region { get; init; } = "us-east-1";
    public string Bucket { get; init; } = "";
    public string AccessKey { get; init; } = "";
    public string PathPrefix { get; init; } = "";
    public string PublicBaseURL { get; init; } = "";
    public bool PathStyle { get; init; }

    /// Buckets with dots break virtual-host TLS (`a.b.s3.amazonaws.com` does not match the wildcard cert).
    public bool EffectivePathStyle => PathStyle || Bucket.Contains('.');

    public string ObjectKey(string fileName)
    {
        var p = PathPrefix.Trim('/');
        return p.Length == 0 ? fileName : $"{p}/{fileName}";
    }

    static string EncodeKey(string key) => string.Join("/", key.Split('/', StringSplitOptions.RemoveEmptyEntries).Select(SigV4.UriEncode));

    public Uri? ObjectURL(string key)
    {
        if (!Uri.TryCreate(Endpoint, UriKind.Absolute, out var u)) return null;
        string port = u.IsDefaultPort ? "" : $":{u.Port}";
        string s = EffectivePathStyle
            ? $"{u.Scheme}://{u.Host}{port}/{Bucket}/{EncodeKey(key)}"
            : $"{u.Scheme}://{Bucket}.{u.Host}{port}/{EncodeKey(key)}";
        return new Uri(s);
    }

    public Uri? PublicURL(string key)
    {
        if (PublicBaseURL.Length > 0)
            return Uri.TryCreate(PublicBaseURL.TrimEnd('/') + "/" + EncodeKey(key), UriKind.Absolute, out var u) ? u : null;
        return ObjectURL(key);
    }
}

/// An HTTP request in plain data, so request building stays testable without a network stack.
public sealed class PreparedRequest
{
    public string Method = "GET";
    public Uri Url;
    /// Header names keep their spelling; lookups ignore case.
    public Dictionary<string, string> Headers = new(StringComparer.OrdinalIgnoreCase);
    public byte[] Body = [];
    public PreparedRequest(Uri url) { Url = url; }
}

/// AWS Signature Version 4 header signing.
public static class SigV4
{
    public static string Sha256Hex(byte[] data) => Convert.ToHexStringLower(SHA256.HashData(data));

    static byte[] Hmac(byte[] key, string msg) => HMACSHA256.HashData(key, Encoding.UTF8.GetBytes(msg));

    /// RFC 3986 unreserved characters stay, everything else is percent-encoded.
    public static string UriEncode(string s)
    {
        var sb = new StringBuilder();
        foreach (var b in Encoding.UTF8.GetBytes(s))
        {
            char c = (char)b;
            if (c is >= 'A' and <= 'Z' or >= 'a' and <= 'z' or >= '0' and <= '9' or '-' or '.' or '_' or '~') sb.Append(c);
            else sb.Append('%').Append(b.ToString("X2"));
        }
        return sb.ToString();
    }

    public static (string stamp, string day) AmzDate(DateTime utc)
    {
        string stamp = utc.ToUniversalTime().ToString("yyyyMMdd'T'HHmmss'Z'", CultureInfo.InvariantCulture);
        return (stamp, stamp[..8]);
    }

    /// Signs `request` in place (adds x-amz-date, x-amz-content-sha256, Authorization).
    public static void Sign(PreparedRequest request, string accessKey, string secretKey, string region,
                            string service = "s3", DateTime? date = null, bool includeContentHash = true)
    {
        var url = request.Url;
        var (stamp, day) = AmzDate(date ?? DateTime.UtcNow);
        string payloadHash = Sha256Hex(request.Body);
        string hostHeader = url.IsDefaultPort ? url.Host : $"{url.Host}:{url.Port}";
        request.Headers["x-amz-date"] = stamp;
        if (includeContentHash) request.Headers["x-amz-content-sha256"] = payloadHash;

        var headers = new SortedDictionary<string, string>(StringComparer.Ordinal) { ["host"] = hostHeader };
        foreach (var (k, v) in request.Headers) headers[k.ToLowerInvariant()] = v.Trim();
        string canonicalHeaders = string.Concat(headers.Select(kv => $"{kv.Key}:{kv.Value}\n"));
        string signedHeaders = string.Join(";", headers.Keys);

        string path = url.AbsolutePath.Length == 0 ? "/" : url.AbsolutePath;
        var pairs = new List<(string, string)>();
        var q = url.Query.TrimStart('?');
        if (q.Length > 0)
            foreach (var part in q.Split('&'))
            {
                var kv = part.Split('=', 2);
                pairs.Add((UriEncode(Uri.UnescapeDataString(kv[0])), UriEncode(kv.Length > 1 ? Uri.UnescapeDataString(kv[1]) : "")));
            }
        pairs.Sort((a, b) => a.Item1 == b.Item1 ? string.CompareOrdinal(a.Item2, b.Item2) : string.CompareOrdinal(a.Item1, b.Item1));
        string query = string.Join("&", pairs.Select(p => $"{p.Item1}={p.Item2}"));

        string canonicalRequest = string.Join("\n", request.Method, path, query, canonicalHeaders, signedHeaders, payloadHash);
        string scope = $"{day}/{region}/{service}/aws4_request";
        string stringToSign = string.Join("\n", "AWS4-HMAC-SHA256", stamp, scope, Sha256Hex(Encoding.UTF8.GetBytes(canonicalRequest)));

        var key = Hmac(Encoding.UTF8.GetBytes("AWS4" + secretKey), day);
        key = Hmac(key, region);
        key = Hmac(key, service);
        key = Hmac(key, "aws4_request");
        string signature = Convert.ToHexStringLower(Hmac(key, stringToSign));
        request.Headers["Authorization"] = $"AWS4-HMAC-SHA256 Credential={accessKey}/{scope}, SignedHeaders={signedHeaders}, Signature={signature}";
    }
}
