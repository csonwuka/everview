# Everview key server

A small Cloudflare Worker that holds the Unsplash and Gemini API keys, so the Mac app doesn't have to. The app sends its requests here; the Worker adds the keys, calls Unsplash or Gemini, and returns only the results. Repeated searches are cached for an hour to save Unsplash quota.

Everything is in `worker.js`. The free Cloudflare plan is plenty.

## Deploy (in the browser, no tools needed)

1. Create a free account at <https://dash.cloudflare.com/sign-up>.
2. Go to **Workers & Pages → Create → Create Worker** ("Start with Hello World"). Name it `everview`, then click **Deploy**.
3. Click **Edit code**, replace everything with the contents of `worker.js`, and click **Deploy**.
4. Back on the Worker's page, open **Settings → Variables and Secrets → Add**. Add two variables with the type set to **Secret**:
   - `UNSPLASH_ACCESS_KEY`: your Unsplash access key
   - `GEMINI_API_KEY`: your Gemini key

   Optionally add `GEMINI_MODEL` as a plain text variable (default `gemini-flash-latest`). Save.
5. Copy the Worker's address, e.g. `everview.<your-name>.workers.dev`, and put it in `Config/Base.xcconfig`:
   ```
   EVERVIEW_SERVER_HOST = everview.<your-name>.workers.dev
   ```
   Use the host only, without `https://`, because xcconfig files treat `//` as the start of a comment.

## Check it works

```sh
curl https://everview.<your-name>.workers.dev/
curl "https://everview.<your-name>.workers.dev/search?query=misty%20lake&per_page=2"
curl -X POST https://everview.<your-name>.workers.dev/expand -H 'Content-Type: application/json' -d '{"description":"misty mountain lakes"}'
```

## Updating

Edit `worker.js`, then paste it into **Edit code** again and click **Deploy**. The app doesn't need rebuilding as long as the endpoints stay the same.
