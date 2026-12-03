import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const allowedDomains = new Set(["gmail.com", "yahoo.com", "outlook.com"]);

function isAllowedEmail(value: string): boolean {
  const parts = value.trim().toLowerCase().split("@");
  return parts.length === 2 && parts[0].length > 0 &&
    allowedDomains.has(parts[1]);
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (request.method !== "POST") {
    return Response.json({ error: "Method not allowed." }, {
      status: 405,
      headers: corsHeaders,
    });
  }

  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const authorization = request.headers.get("Authorization");
  if (!url || !anonKey || !serviceRoleKey || !authorization) {
    return Response.json({ error: "Server configuration is incomplete." }, {
      status: 500,
      headers: corsHeaders,
    });
  }

  const userClient = createClient(url, anonKey, {
    global: { headers: { Authorization: authorization } },
  });
  const admin = createClient(url, serviceRoleKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  });

  const { data: userResult, error: authError } = await userClient.auth.getUser();
  if (authError || !userResult.user) {
    return Response.json({ error: "Authentication required." }, {
      status: 401,
      headers: corsHeaders,
    });
  }

  const { data: caller, error: profileError } = await admin
    .from("profiles")
    .select("id, role")
    .eq("auth_user_id", userResult.user.id)
    .maybeSingle();
  if (profileError) {
    console.error("Could not verify the administrator profile:", profileError);
    return Response.json({ error: "Unable to verify administrator access." }, {
      status: 500,
      headers: corsHeaders,
    });
  }
  if (caller?.role !== "superadmin") {
    return Response.json({ error: "Superadmin access required." }, {
      status: 403,
      headers: corsHeaders,
    });
  }

  let input: Record<string, unknown>;
  try {
    input = await request.json();
  } catch {
    return Response.json({ error: "Invalid JSON request." }, {
      status: 400,
      headers: corsHeaders,
    });
  }

  const action = input.action;
  const name = typeof input.name === "string" ? input.name.trim() : "";
  const email = typeof input.email === "string"
    ? input.email.trim().toLowerCase()
    : "";
  const contactNumber = typeof input.contact_number === "string"
    ? input.contact_number.trim()
    : "";
  if ((action !== "create" && action !== "update") ||
    name.length === 0 || !isAllowedEmail(email) || contactNumber.length === 0) {
    return Response.json({ error: "Enter valid landlord details." }, {
      status: 400,
      headers: corsHeaders,
    });
  }

  if (action === "create") {
    const password = typeof input.password === "string" ? input.password : "";
    const apartmentName = typeof input.apartment_name === "string"
      ? input.apartment_name.trim()
      : "";
    const location = typeof input.location === "string"
      ? input.location.trim()
      : "";
    const totalFloors = Number(input.total_floors);
    const totalRooms = Number(input.total_rooms);
    const monthlyRent = Number(input.monthly_rent);
    if (password.length < 6 || apartmentName.length === 0 ||
      location.length === 0 || !Number.isInteger(totalFloors) ||
      totalFloors < 1 || !Number.isInteger(totalRooms) || totalRooms < 1 ||
      !Number.isFinite(monthlyRent) || monthlyRent <= 0) {
      return Response.json({ error: "Enter valid account and apartment details." }, {
        status: 400,
        headers: corsHeaders,
      });
    }

    const { count, error: countError } = await admin
      .from("profiles")
      .select("id", { count: "exact", head: true })
      .eq("role", "landlord")
      .not("landlord_code", "is", null);
    if (countError) {
      console.error("Could not count landlord accounts:", countError);
      return Response.json({ error: "Unable to load landlord accounts." }, {
        status: 500,
        headers: corsHeaders,
      });
    }
    if ((count ?? 0) >= 2) {
      return Response.json({ error: "LANDLORD_LIMIT_REACHED" }, {
        status: 409,
        headers: corsHeaders,
      });
    }

    const landlordCode = `L-${String((count ?? 0) + 1).padStart(3, "0")}`;
    const { data: created, error: createError } = await admin.auth.admin
      .createUser({
        email,
        password,
        email_confirm: true,
        user_metadata: { name },
      });
    if (createError || !created.user) {
      console.error("Could not create landlord authentication:", createError);
      return Response.json({
        error: createError?.message ?? "Could not create landlord account.",
      }, { status: 400, headers: corsHeaders });
    }

    const { error: guestCleanupError } = await admin
      .from("guest_accounts")
      .delete()
      .eq("auth_user_id", created.user.id);
    if (guestCleanupError) {
      console.error("Could not clear temporary signup profile:", guestCleanupError);
      await admin.auth.admin.deleteUser(created.user.id);
      return Response.json({ error: "Could not prepare landlord account." }, {
        status: 500,
        headers: corsHeaders,
      });
    }

    const { data: profile, error: profileUpdateError } = await admin
      .from("profiles")
      .insert({
        auth_user_id: created.user.id,
        role: "landlord",
        name,
        email,
        contact_number: contactNumber,
        landlord_code: landlordCode,
        tenant_code: null,
        activated: true,
      })
      .select("id")
      .single();
    if (profileUpdateError || !profile) {
      console.error("Could not create landlord profile:", profileUpdateError);
      await admin.auth.admin.deleteUser(created.user.id);
      return Response.json({ error: "Could not create landlord profile." }, {
        status: 500,
        headers: corsHeaders,
      });
    }

    const { error: apartmentError } = await admin
      .from("landlord_apartments")
      .insert({
        landlord_id: profile.id,
        apartment_name: apartmentName,
        location,
        total_floors: totalFloors,
        total_rooms: totalRooms,
        monthly_rent: monthlyRent,
        pet_friendly: input.pet_friendly === true,
        price_tier: typeof input.price_tier === "string"
          ? input.price_tier
          : "Standard",
      });
    if (apartmentError) {
      console.error("Could not create landlord apartment:", apartmentError);
      await admin.from("profiles").delete().eq("id", profile.id);
      await admin.auth.admin.deleteUser(created.user.id);
      return Response.json({ error: "Could not create landlord property." }, {
        status: 500,
        headers: corsHeaders,
      });
    }

    return Response.json({
      id: profile.id,
      landlord_code: landlordCode,
    }, { headers: corsHeaders });
  }

  const landlordId = Number(input.landlord_id);
  if (!Number.isInteger(landlordId) || landlordId < 1) {
    return Response.json({ error: "Invalid landlord account." }, {
      status: 400,
      headers: corsHeaders,
    });
  }
  const { data: landlord, error: landlordError } = await admin
    .from("profiles")
    .select("auth_user_id")
    .eq("id", landlordId)
    .eq("role", "landlord")
    .maybeSingle();
  if (landlordError || !landlord?.auth_user_id) {
    return Response.json({ error: "Landlord account not found." }, {
      status: 404,
      headers: corsHeaders,
    });
  }

  const authUpdate: { email: string; password?: string } = { email };
  if (typeof input.password === "string" && input.password.length > 0) {
    if (input.password.length < 6) {
      return Response.json({ error: "Password must be at least 6 characters." }, {
        status: 400,
        headers: corsHeaders,
      });
    }
    authUpdate.password = input.password;
  }
  const { error: updateAuthError } = await admin.auth.admin
    .updateUserById(landlord.auth_user_id, authUpdate);
  if (updateAuthError) {
    console.error("Could not update landlord authentication:", updateAuthError);
    return Response.json({ error: updateAuthError.message }, {
      status: 400,
      headers: corsHeaders,
    });
  }

  const { error: updateProfileError } = await admin
    .from("profiles")
    .update({ name, email, contact_number: contactNumber })
    .eq("id", landlordId);
  if (updateProfileError) {
    console.error("Could not update landlord profile:", updateProfileError);
    return Response.json({ error: "Could not update landlord profile." }, {
      status: 500,
      headers: corsHeaders,
    });
  }

  return Response.json({ id: landlordId }, { headers: corsHeaders });
});
